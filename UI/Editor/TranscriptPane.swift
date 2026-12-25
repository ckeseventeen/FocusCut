import SwiftUI
import AppKit

/// 逐字稿编辑栏（剪辑台左栏：按片段卡片展示，删字即剪画面）。
struct TranscriptPane: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    let model: EditorModel
    var onOpenSettings: (() -> Void)? = nil
    @FocusState private var isTranscriptFocused: Bool
    @State private var searchQuery = ""
    @State private var editingWordIndex: Int?
    @State private var wordDraft = ""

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

            if model.loadState == .ready && !model.words.isEmpty && !isOffscreenShot {
                searchFieldBar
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
        .alert(
            "修改识别文字",
            isPresented: Binding(
                get: { editingWordIndex != nil },
                set: { if !$0 { editingWordIndex = nil } }
            )
        ) {
            TextField("文字内容", text: $wordDraft)
            Button("保存") {
                if let editingWordIndex {
                    model.renameWord(at: editingWordIndex, to: wordDraft)
                }
                editingWordIndex = nil
            }
            Button("取消", role: .cancel) { editingWordIndex = nil }
        } message: {
            Text("仅修正逐字稿显示文本，不改变时间轴位置。")
        }
    }

    // MARK: - 顶栏

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: tokens.spacing.xs) {
                Text("逐字稿")
                    .font(.system(size: tokens.type.body, weight: .semibold))
                    .foregroundStyle(tokens.palette.textPrimary)
                Spacer(minLength: 0)
                if model.loadState == .ready {
                    Text("\(model.words.count) 词 · \(Timecode.duration(us: model.timelineDurationUs))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if model.loadState == .ready {
                HStack(spacing: 6) {
                    if !isOffscreenShot {
                        Button("脚本粗剪", systemImage: "doc.text.magnifyingglass") {
                            model.requestScriptRoughCut()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("对照提词器脚本自动删去 NG 重录、修正术语并保护自由发挥区间")
                        Button("去口头禅", systemImage: "text.badge.minus") {
                            model.requestFillerCut()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("按整词清理明确犹豫词（嗯/呃/um/uh）与口吃重复，自动保护操作画面")
                    }
                    Button("去静音", systemImage: "waveform.slash") {
                        model.requestOfflineSilenceCut()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("本地离线自动剪除长静音停顿")
                    Spacer(minLength: 0)
                }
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

    private var searchFieldBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("搜索口播文字…", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.callout)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(tokens.palette.controlBackground)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(tokens.palette.border, lineWidth: 0.75)
        )
    }

    private var segmentsStack: some View {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let grouped = groupedSegments(filtering: trimmedQuery)
        let orphaned = orphanedWordIndices(filtering: trimmedQuery)

        return VStack(alignment: .leading, spacing: tokens.spacing.xs) {
            if !trimmedQuery.isEmpty && grouped.isEmpty && orphaned.isEmpty {
                Text("未找到包含“\(trimmedQuery)”的文字")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(grouped, id: \.segment.id) { entry in
                    segmentCard(segment: entry.segment, wordIndices: entry.indices, query: trimmedQuery)
                }

                if !orphaned.isEmpty {
                    flowCard(wordIndices: orphaned, query: trimmedQuery)
                }
            }
        }
    }

    private func segmentCard(segment: Segment, wordIndices: [Int], query: String) -> some View {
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
                TranscriptWordFlow(
                    spaceID: "seg-\(segment.id)",
                    model: model,
                    wordIndices: wordIndices,
                    searchQuery: query,
                    onFocusTranscript: { isTranscriptFocused = true },
                    onBeginRename: { beginRename(wordAt: $0) }
                )
            }
        }
        .modifier(SegmentGroupStyle(isCut: isCut, isActive: isActive, isOffscreenShot: isOffscreenShot))
    }

    private func flowCard(wordIndices: [Int], query: String) -> some View {
        GroupBox {
            TranscriptWordFlow(
                spaceID: "orphan-flow",
                model: model,
                wordIndices: wordIndices,
                searchQuery: query,
                onFocusTranscript: { isTranscriptFocused = true },
                onBeginRename: { beginRename(wordAt: $0) }
            )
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

    private var footerHints: some View {
        HStack(spacing: tokens.spacing.xs) {
            Text("拖拽或⇧连选 · 右键改字 · ⌫剪除")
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

    private func groupedSegments(filtering query: String) -> [SegmentWords] {
        model.timeline.segments.compactMap { seg in
            let indices = model.words.indices.filter { seg.range.contains(model.words[$0].startUs) }
            if !query.isEmpty && !indices.contains(where: { model.words[$0].text.localizedCaseInsensitiveContains(query) }) {
                return nil
            }
            return SegmentWords(segment: seg, indices: indices)
        }
    }

    private func orphanedWordIndices(filtering query: String) -> [Int] {
        let indices = model.words.indices.filter { model.segmentIndex(containingWordAt: $0) == nil }
        guard !query.isEmpty else { return indices }
        return indices.contains { model.words[$0].text.localizedCaseInsensitiveContains(query) } ? indices : []
    }

    private func beginRename(wordAt index: Int) {
        guard model.words.indices.contains(index) else { return }
        wordDraft = model.words[index].text
        editingWordIndex = index
    }

    private var validationMessage: String {
        guard let first = model.validationErrors.first else { return "" }
        let suffix = model.validationErrors.count > 1 ? "（共 \(model.validationErrors.count) 处）" : ""
        return "这次改动没有生效，原内容已保留：\(first.description)\(suffix)"
    }
}
