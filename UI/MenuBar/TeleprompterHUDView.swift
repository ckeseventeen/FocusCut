import SwiftUI

/// 顶置隐身提词器浮窗视图（自适应可缩放、完整显示全文、平滑滚动聚焦当前句）。
struct TeleprompterHUDView: View {

    @Bindable var model: TeleprompterModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerBar
            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            progressBar
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(
            minWidth: AppConstants.prompterHUDMinWidth,
            maxWidth: .infinity,
            minHeight: AppConstants.prompterHUDMinHeight,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.black.opacity(0.82))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(borderColor, lineWidth: model.trackerState.isHoldingOffScript ? 1.8 : 1.0)
        )
    }

    private var borderColor: Color {
        if model.trackerState.isHoldingOffScript {
            return .orange.opacity(0.85)
        }
        if case .manualPaused = model.trackerState {
            return .yellow.opacity(0.65)
        }
        return .white.opacity(0.18)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            statusPill
            Spacer(minLength: 4)
            if let chapter = model.currentSentence?.chapterTitle {
                Text(chapter)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
            Text("\(min(model.currentSentenceIndex + 1, max(1, model.document.sentences.count)))/\(max(1, model.document.sentences.count))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.52))
                .fixedSize()
            if !model.isClickThroughEnabled {
                controlButtons
            }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 6, height: 6)
            Text(statusText)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(Capsule().fill(.white.opacity(0.12)))
    }

    private var statusDotColor: Color {
        switch model.trackerState {
        case .tracking:
            return model.mode == .autoScroll ? .cyan : .green
        case .holdingOffScript:
            return .orange
        case .manualPaused:
            return .yellow
        }
    }

    private var statusText: String {
        switch model.trackerState {
        case .tracking:
            switch model.mode {
            case .script: return model.speechListeningActive ? "语音跟随" : "逐字稿"
            case .cueCards: return "提纲提示"
            case .autoScroll: return "匀速 \(model.wordsPerMinute) WPM"
            }
        case .holdingOffScript:
            return "自由发挥中 · 说回原稿自动接回"
        case .manualPaused:
            return "已暂停"
        }
    }

    private var controlButtons: some View {
        HStack(spacing: 8) {
            Button { model.previousSentence() } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.82))
            .help("上一句")

            Button { model.advanceSentence() } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.82))
            .help("下一句")

            Button { model.cycleHUDSizePreset() } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.82))
            .help("切换浮窗尺寸（紧凑 / 标准 / 宽大）")

            Button(action: onClose) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.72))
            .help("关闭提词器")
        }
        .font(.caption2)
    }

    @ViewBuilder
    private var contentArea: some View {
        if model.document.sentences.isEmpty {
            Text("尚未输入提词脚本")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.6))
        } else if model.mode == .cueCards {
            cueCardsContent
        } else {
            scrollingScriptContent
        }
    }

    private var scrollingScriptContent: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: !model.isClickThroughEnabled) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(model.document.sentences) { sentence in
                        sentenceRow(sentence)
                            .id(sentence.index)
                    }
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                proxy.scrollTo(model.currentSentenceIndex, anchor: .top)
            }
            .onChange(of: model.currentSentenceIndex) { _, newIndex in
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo(newIndex, anchor: .top)
                }
            }
        }
    }

    private func sentenceRow(_ sentence: ScriptSentence) -> some View {
        let isCurrent = sentence.index == model.currentSentenceIndex
        let isPast = sentence.index < model.currentSentenceIndex
        let textSize = isCurrent
            ? model.fontSize
            : max(12, model.fontSize - (isPast ? 3 : 2))

        return HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(isCurrent ? (model.trackerState.isHoldingOffScript ? Color.orange : Color.accentColor) : .clear)
                .frame(width: 3)
                .padding(.vertical, 3)

            Text(sentence.text)
                .font(.system(size: textSize, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? .white : .white.opacity(isPast ? 0.32 : 0.65))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, isCurrent ? 6 : 2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isCurrent ? .white.opacity(0.11) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if !model.isClickThroughEnabled {
                model.jumpToSentence(sentence.index)
            }
        }
    }

    private var cueCardsContent: some View {
        ScrollView(.vertical, showsIndicators: !model.isClickThroughEnabled) {
            VStack(alignment: .leading, spacing: 10) {
                if let current = model.currentSentence {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(current.cueKeywords, id: \.self) { keyword in
                            Text(keyword)
                                .font(.system(size: max(13, model.fontSize - 1), weight: .semibold))
                                .foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.18)))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(current.text)
                        .font(.system(size: max(12, model.fontSize - 2)))
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let next = model.nextSentence {
                    Text("下一条：\(next.cueKeywords.joined(separator: " · "))")
                        .font(.system(size: max(12, model.fontSize - 3)))
                        .foregroundStyle(.white.opacity(0.50))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14))
                Capsule()
                    .fill(model.trackerState.isHoldingOffScript ? .orange : .white.opacity(0.75))
                    .frame(width: max(4, geo.size.width * model.progressRatio))
            }
        }
        .frame(height: 3)
    }
}
