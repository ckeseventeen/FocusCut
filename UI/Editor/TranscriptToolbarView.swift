import SwiftUI

/// 逐字稿顶栏：第一行标题与词数/时长，第二行使用 `FlowLayout` 自动换行容纳操作按钮，防止 280pt 窄栏裁切。
struct TranscriptToolbarView: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    let model: EditorModel

    var body: some View {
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
                FlowLayout(spacing: 6, lineSpacing: 6) {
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
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
