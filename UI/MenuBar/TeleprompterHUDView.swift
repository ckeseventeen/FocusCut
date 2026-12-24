import SwiftUI

/// 顶置窄幅隐身提词器浮窗视图（紧贴摄像头下方，抑制眼球大幅扫视）。
struct TeleprompterHUDView: View {

    @Bindable var model: TeleprompterModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerBar
            contentArea
            progressBar
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(
            width: AppConstants.prompterHUDDefaultWidth,
            height: AppConstants.prompterHUDDefaultHeight,
            alignment: .topLeading
        )
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.black.opacity(0.78))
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
        HStack(spacing: 6) {
            Button { model.previousSentence() } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.8))

            Button { model.advanceSentence() } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.8))

            Button(action: onClose) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.7))
        }
        .font(.caption2)
    }

    @ViewBuilder
    private var contentArea: some View {
        if model.mode == .cueCards, let current = model.currentSentence {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(current.cueKeywords.prefix(4), id: \.self) { keyword in
                        Text(keyword)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(AppConstants.prompterMinimumTextScale)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.16)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let next = model.nextSentence {
                    Text("下一条：\(next.cueKeywords.prefix(3).joined(separator: " · "))")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
        } else if let current = model.currentSentence {
            VStack(alignment: .leading, spacing: 4) {
                Text(current.text)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(AppConstants.prompterCurrentSentenceLineLimit)
                    .minimumScaleFactor(AppConstants.prompterMinimumTextScale)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                if let next = model.nextSentence {
                    Text(next.text)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.52))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        } else {
            Text("尚未输入提词脚本")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.6))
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
