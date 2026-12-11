import SwiftUI

/// 底部时间条（ui.md §1「剪辑台」）。
///
/// 显示：刻度、段（keep / cut）、缩放块、布局点、播放头。
/// 交互（ui.md §2）：拖动缩放块调整区间；点布局点切换布局；拖动刻度区移动播放头。
///
/// 横轴是**源时间**（D3）；时间线时间由 segments 推导，不在这里画第二套刻度。
struct TimelineBar: View {

    @Environment(\.designTokens) private var tokens
    @State private var model: EditorModel
    /// 拖动缩放块时记下起始位置，避免每次 `onChanged` 累加漂移。
    @State private var zoomDragOrigins: [String: Int64] = [:]

    init(model: EditorModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        GeometryReader { proxy in
            let inset = tokens.spacing.panelPadding
            let width = max(1, proxy.size.width - inset * 2)
            let duration = max(1, self.model.project.sourceDurationUs)

            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: tokens.spacing.xs) {
                    ruler(width: width, duration: duration)
                    segmentLane(width: width, duration: duration)
                    zoomLane(width: width, duration: duration)
                }

                Rectangle()
                    .fill(tokens.palette.recording)
                    .frame(width: 2, height: proxy.size.height)
                    .offset(x: x(self.model.playheadUs, width: width, duration: duration))
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, inset)
            .padding(.vertical, tokens.spacing.s)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .frame(height: tokens.metrics.timelineHeight)
        .background(tokens.palette.cardBackground)
    }

    // MARK: - 换算

    private func x(_ us: Int64, width: CGFloat, duration: Int64) -> CGFloat {
        CGFloat(us) / CGFloat(duration) * width
    }

    private var laneHeight: CGFloat {
        tokens.metrics.timelineHeight / 5
    }

    // MARK: - 刻度

    private func ruler(width: CGFloat, duration: Int64) -> some View {
        let interval = max(1, duration / 4)
        return ZStack(alignment: .topLeading) {
            ForEach(0...4, id: \.self) { index in
                let us = Int64(index) * interval
                Text(Timecode.string(us: us))
                    .font(.system(size: tokens.type.caption, design: .monospaced))
                    .foregroundStyle(tokens.palette.textWeak)
                    // 整体右移一个最小间距：播放头停在 0 秒时，红色竖线不会压住第一个字符。
                    .offset(
                        x: min(x(us, width: width, duration: duration), max(0, width - tokens.spacing.xl * 2))
                            + tokens.spacing.xxs
                    )
            }
        }
        .frame(height: laneHeight * 0.6, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let ratio = min(max(0, value.location.x / width), 1)
                    self.model.playheadUs = Int64(ratio * CGFloat(duration))
                }
        )
    }

    // MARK: - 段

    private func segmentLane(width: CGFloat, duration: Int64) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(self.model.timeline.segments, id: \.id) { segment in
                let startX = x(segment.sourceStartUs, width: width, duration: duration)
                let endX = x(segment.sourceEndUs, width: width, duration: duration)

                RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                    .fill(
                        segment.status == .keep
                            ? tokens.palette.accent.opacity(0.22)
                            : tokens.palette.textWeak.opacity(0.18)
                    )
                    .frame(width: max(2, endX - startX - 2), height: laneHeight)
                    .overlay(alignment: .leading) {
                        if segment.status == .keep {
                            Button {
                                self.model.toggleLayout(segmentID: segment.id)
                            } label: {
                                Circle()
                                    .fill(tokens.palette.accent)
                                    .frame(width: tokens.spacing.s, height: tokens.spacing.s)
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, tokens.spacing.xxs)
                            .help("切换该段的布局")
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if let reason = segment.reason {
                            Text(reason)
                                .font(.system(size: tokens.type.caption))
                                .foregroundStyle(tokens.palette.textSecondary)
                                .padding(.trailing, tokens.spacing.xxs)
                                .lineLimit(1)
                        }
                    }
                    .offset(x: startX)
            }
        }
        .frame(height: laneHeight, alignment: .topLeading)
    }

    // MARK: - 缩放块

    private func zoomLane(width: CGFloat, duration: Int64) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(self.model.timeline.zooms, id: \.id) { zoom in
                let startX = x(zoom.sourceStartUs, width: width, duration: duration)
                let endX = x(zoom.sourceEndUs, width: width, duration: duration)

                Capsule()
                    .fill(tokens.palette.warning.opacity(0.55))
                    .frame(width: max(4, endX - startX), height: laneHeight * 0.6)
                    .overlay(
                        Text(String(format: "%.1f×", zoom.scale))
                            .font(.system(size: tokens.type.caption, design: .monospaced))
                            .foregroundStyle(tokens.palette.textPrimary)
                    )
                    .offset(x: startX)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                let origin = self.zoomDragOrigins[zoom.id] ?? zoom.sourceStartUs
                                if self.zoomDragOrigins[zoom.id] == nil {
                                    self.zoomDragOrigins[zoom.id] = zoom.sourceStartUs
                                }
                                let deltaUs = Int64(value.translation.width / width * CGFloat(duration))
                                self.model.nudgeZoom(id: zoom.id, toStartUs: origin + deltaUs)
                            }
                            .onEnded { _ in
                                self.zoomDragOrigins[zoom.id] = nil
                            }
                    )
            }
        }
        .frame(height: laneHeight * 0.6, alignment: .topLeading)
    }
}
