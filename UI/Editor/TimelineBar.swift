import SwiftUI

/// 底部专业多轨时间轴（左轨道头+快捷切分/加缩放钮 + 精密刻度尺 + 画面段轨 + 缩放胶囊轨 + 播放头）。
///
/// 横轴始终是**源时间**（D3），确保剪掉一段后其余缩放或段落不会漂移。
struct TimelineBar: View {

    @Environment(\.designTokens) private var tokens
    let model: EditorModel
    /// 拖动/调长缩放块时记下起始区间与拖动前的时间线快照，结束时只写一次撤销快照。
    @State private var zoomDragOriginRanges: [String: (startUs: Int64, endUs: Int64)] = [:]
    @State private var zoomDragOriginTimelines: [String: Timeline] = [:]

    private let headerWidth: CGFloat = 122
    private let rulerHeight: CGFloat = 26
    private let segmentLaneHeight: CGFloat = 72
    private let zoomLaneHeight: CGFloat = 40

    init(model: EditorModel) {
        self.model = model
    }

    var body: some View {
        HStack(spacing: 0) {
            trackHeaders
                .frame(width: headerWidth)
            Rectangle()
                .fill(tokens.palette.border)
                .frame(width: 1)
            lanesArea
        }
        .frame(height: tokens.metrics.timelineHeight)
        .background(tokens.palette.chromeBackground)
    }

    // MARK: - 左侧轨道头

    private var trackHeaders: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Timecode.string(us: model.playheadUs))
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(tokens.palette.recording)
                .frame(height: rulerHeight, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "film")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.palette.accent)
                    Text("画面轨")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.palette.textPrimary)
                }
                Button {
                    model.splitSegmentAtPlayhead()
                } label: {
                    Label("切分", systemImage: "scissors")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(tokens.palette.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(tokens.palette.controlBackground)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(tokens.palette.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .help("在播放头处切开片段")
            }
            .frame(height: segmentLaneHeight, alignment: .leading)

            HStack(spacing: 4) {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.palette.warning)
                Text("缩放")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tokens.palette.textPrimary)
                Spacer(minLength: 0)
                let activeZoom = model.activeZoom
                let zoomAtPlayhead = model.timeline.zooms.first(where: { $0.range.contains(model.playheadUs) })
                let canZoomIn = zoomAtPlayhead.map { $0.scale < AppConstants.zoomMaxScale - 0.001 } ?? true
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
            .frame(height: zoomLaneHeight, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 右侧轨道区域

    private var lanesArea: some View {
        GeometryReader { proxy in
            let inset = tokens.spacing.m
            let width = max(1, proxy.size.width - inset * 2)
            let duration = max(1, model.project.sourceDurationUs)
            let playheadX = x(model.playheadUs, width: width, duration: duration)

            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 10) {
                    ruler(width: width, duration: duration)
                    segmentLane(width: width, duration: duration)
                    zoomLane(width: width, duration: duration)
                }

                TimelinePlayheadNeedle(height: proxy.size.height - 8)
                    .offset(x: playheadX - 6, y: 2)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, inset)
            .padding(.vertical, 10)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }

    private func x(_ us: Int64, width: CGFloat, duration: Int64) -> CGFloat {
        CGFloat(us) / CGFloat(duration) * width
    }

    // MARK: - 精密刻度尺（杜绝末端时间戳碰撞）

    private func ruler(width: CGFloat, duration: Int64) -> some View {
        let majorInterval = max(1, duration / 4)
        let minorTicks = 20

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(tokens.palette.border)
                .frame(height: 1)
                .offset(y: rulerHeight - 1)

            ForEach(0...minorTicks, id: \.self) { tick in
                let isMajor = tick % 5 == 0
                let tickX = CGFloat(tick) / CGFloat(minorTicks) * width
                Rectangle()
                    .fill(isMajor ? tokens.palette.textSecondary.opacity(0.6) : tokens.palette.textWeak.opacity(0.4))
                    .frame(width: 1, height: isMajor ? 7 : 4)
                    .offset(x: min(tickX, max(0, width - 1)), y: rulerHeight - (isMajor ? 7 : 4))
            }

            ForEach(0...3, id: \.self) { index in
                let us = Int64(index) * majorInterval
                let labelX = index == 0 ? 12 : x(us, width: width, duration: duration) + 4
                if labelX + 125 < width || index == 0 {
                    Text(Timecode.string(us: us))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(tokens.palette.textSecondary)
                        .offset(x: labelX, y: 1)
                }
            }

            if width >= 260 {
                HStack {
                    Spacer(minLength: 0)
                    Text(Timecode.string(us: duration))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(tokens.palette.textSecondary)
                }
                .frame(width: width)
                .offset(y: 1)
            }
        }
        .frame(width: width, height: rulerHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let ratio = min(max(0, value.location.x / width), 1)
                    model.playheadUs = Int64(ratio * CGFloat(duration))
                }
        )
    }

    // MARK: - 画面段轨

    private func segmentLane(width: CGFloat, duration: Int64) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.timeline.segments, id: \.id) { segment in
                let startX = x(segment.sourceStartUs, width: width, duration: duration)
                let endX = x(segment.sourceEndUs, width: width, duration: duration)
                let segWidth = max(4, endX - startX - 3)

                let safeDuration = max(1, duration)
                TimelineSegmentCard(
                    segment: segment,
                    width: segWidth,
                    height: segmentLaneHeight,
                    waveformBins: model.waveformBins,
                    startFraction: Double(segment.sourceStartUs) / Double(safeDuration),
                    endFraction: Double(segment.sourceEndUs) / Double(safeDuration),
                    onToggleLayout: { model.toggleLayout(segmentID: segment.id) },
                    onToggleCut: { model.toggleSegmentCut(segmentID: segment.id) },
                    onSplitAtPlayhead: { model.splitSegmentAtPlayhead() },
                    onSeekRatio: { ratio in
                        model.playheadUs = segment.sourceStartUs + Int64(ratio * Double(segment.range.durationUs))
                    }
                )
                .offset(x: startX)
            }
        }
        .frame(width: width, height: segmentLaneHeight, alignment: .topLeading)
    }

    // MARK: - 缩放胶囊轨

    private func zoomLane(width: CGFloat, duration: Int64) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                .fill(tokens.palette.windowBackground.opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                        .stroke(tokens.palette.border, lineWidth: 0.75)
                )

            let sortedZooms = model.timeline.zooms.sorted { $0.sourceStartUs < $1.sourceStartUs }
            ForEach(Array(sortedZooms.enumerated()), id: \.element.id) { index, zoom in
                let startX = x(zoom.sourceStartUs, width: width, duration: duration)
                let endX = x(zoom.sourceEndUs, width: width, duration: duration)
                let nextStartX = (index + 1 < sortedZooms.count)
                    ? x(sortedZooms[index + 1].sourceStartUs, width: width, duration: duration)
                    : width
                let available = min(width - startX, nextStartX - startX - 2)
                let maxVisualWidth = max(4, available)
                let preferredMinWidth = min(32, maxVisualWidth)
                let blockWidth = min(max(endX - startX, preferredMinWidth), maxVisualWidth)

                TimelineZoomBlock(
                    zoom: zoom,
                    width: blockWidth,
                    height: zoomLaneHeight - 6,
                    isSelected: model.selectedZoomID == zoom.id,
                    onSelect: {
                        model.selectedZoomID = zoom.id
                        model.playheadUs = zoom.sourceStartUs
                    },
                    onMoveChanged: { translationWidth in
                        let origin = ensureZoomDragOrigin(for: zoom)
                        let deltaUs = Int64(translationWidth / max(1, width) * CGFloat(duration))
                        model.previewNudgeZoom(id: zoom.id, toStartUs: origin.startUs + deltaUs)
                    },
                    onMoveEnded: {
                        finishZoomDrag(id: zoom.id)
                    },
                    onResizeLeadingChanged: { translationWidth in
                        let origin = ensureZoomDragOrigin(for: zoom)
                        let deltaUs = Int64(translationWidth / max(1, width) * CGFloat(duration))
                        model.previewResizeZoom(id: zoom.id, newStartUs: origin.startUs + deltaUs, newEndUs: nil)
                    },
                    onResizeLeadingEnded: {
                        finishZoomDrag(id: zoom.id)
                    },
                    onResizeTrailingChanged: { translationWidth in
                        let origin = ensureZoomDragOrigin(for: zoom)
                        let deltaUs = Int64(translationWidth / max(1, width) * CGFloat(duration))
                        model.previewResizeZoom(id: zoom.id, newStartUs: nil, newEndUs: origin.endUs + deltaUs)
                    },
                    onResizeTrailingEnded: {
                        finishZoomDrag(id: zoom.id)
                    }
                )
                .offset(x: startX)
                .contextMenu {
                    Button("点击画面设焦点") {
                        model.selectedZoomID = zoom.id
                        model.playheadUs = zoom.sourceStartUs
                        model.isPickingZoomTarget = true
                    }
                    Divider()
                    Button("缩小", systemImage: "minus.magnifyingglass") {
                        model.selectedZoomID = zoom.id
                        model.stepZoomScale(id: zoom.id, direction: -1)
                    }
                    Button("放大", systemImage: "plus.magnifyingglass") {
                        model.selectedZoomID = zoom.id
                        model.stepZoomScale(id: zoom.id, direction: 1)
                    }
                    .disabled(zoom.scale >= AppConstants.zoomMaxScale - 0.001)
                    Divider()
                    ForEach(AppConstants.zoomScalePresets, id: \.self) { scale in
                        Button(String(format: "缩放 %.1f×", scale)) {
                            model.selectedZoomID = zoom.id
                            model.setZoomScale(id: zoom.id, scale: scale)
                        }
                    }
                    Divider()
                    Button("删除此缩放", role: .destructive) {
                        model.deleteZoom(id: zoom.id)
                    }
                }
            }
        }
        .frame(width: width, height: zoomLaneHeight, alignment: .leading)
    }

    private func ensureZoomDragOrigin(for zoom: Zoom) -> (startUs: Int64, endUs: Int64) {
        if let existing = zoomDragOriginRanges[zoom.id] {
            return existing
        }
        let origin = (startUs: zoom.sourceStartUs, endUs: zoom.sourceEndUs)
        zoomDragOriginRanges[zoom.id] = origin
        zoomDragOriginTimelines[zoom.id] = model.timeline
        model.selectedZoomID = zoom.id
        return origin
    }

    private func finishZoomDrag(id: String) {
        if let originTimeline = zoomDragOriginTimelines.removeValue(forKey: id) {
            model.commitZoomDrag(from: originTimeline)
        }
        zoomDragOriginRanges[id] = nil
    }
}
