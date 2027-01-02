import SwiftUI

/// 独立订阅 `model.playheadUs` 的轻量时间轴叠加视图，避免 30fps 播放期间触发刻度尺、波形和缩放轨重排。
struct TimelinePlayheadTimecodeView: View {

    @Environment(\.designTokens) private var tokens
    let model: EditorModel

    var body: some View {
        Text(Timecode.string(us: model.playheadUs))
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundStyle(tokens.palette.recording)
    }
}

struct TimelineZoomHeaderControls: View {

    @Environment(\.designTokens) private var tokens
    let model: EditorModel

    var body: some View {
        let activeZoom = model.activeZoom
        let zoomAtPlayhead = model.timeline.zooms.first(where: { $0.range.contains(model.playheadUs) })
        let canZoomIn = zoomAtPlayhead.map { $0.scale < AppConstants.zoomMaxScale - 0.001 } ?? true

        HStack(spacing: 4) {
            Button {
                if let activeZoom {
                    model.selectedZoomID = activeZoom.id
                    model.stepZoomScale(id: activeZoom.id, direction: -1)
                }
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(activeZoom == nil ? tokens.palette.textWeak : tokens.palette.textPrimary)
                    .frame(width: 20, height: 20)
                    .background(tokens.palette.controlBackground)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(tokens.palette.border, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .disabled(activeZoom == nil)
            .help(activeZoom == nil ? "先选中或定位到缩放块再缩小" : "缩小缩放倍数（到 1.0× 恢复原大小）")

            Button {
                model.zoomInOrAddAtPlayhead()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(canZoomIn ? tokens.palette.textPrimary : tokens.palette.textWeak)
                    .frame(width: 20, height: 20)
                    .background(tokens.palette.controlBackground)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(tokens.palette.border, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .disabled(!canZoomIn)
            .help(zoomAtPlayhead == nil ? "在播放头处新增自动缩放" : "放大当前缩放倍数")
        }
    }
}

struct TimelinePlayheadOverlay: View {

    let model: EditorModel
    let width: CGFloat
    let duration: Int64
    let height: CGFloat

    var body: some View {
        let playheadX = CGFloat(model.playheadUs) / CGFloat(max(1, duration)) * width
        TimelinePlayheadNeedle(height: height)
            .offset(x: playheadX - 6, y: 2)
            .allowsHitTesting(false)
    }
}
