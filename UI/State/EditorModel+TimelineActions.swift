import Foundation

/// 时间线手动剪辑操作（在播放头处切开片段、剪除/恢复段落、新增/删除/调整缩放倍数）。
///
/// 全部修改经由 `applyEdit` 提交：自动校验 EDL 并留存可撤销快照（D5 / D8）。
extension EditorModel {

    /// 在当前播放头位置把所在 `.keep` 片段一分为二，两侧至少留 200ms 避免极短碎段。
    func splitSegmentAtPlayhead() {
        let cutUs = playheadUs
        let minEdgeUs: Int64 = 200_000
        guard let index = timeline.segments.firstIndex(where: { $0.range.contains(cutUs) }),
              timeline.segments[index].status == .keep else {
            pipelineMessage = "请把播放头放在保留片段内部再切分"
            return
        }
        let seg = timeline.segments[index]
        guard cutUs - seg.sourceStartUs >= minEdgeUs,
              seg.sourceEndUs - cutUs >= minEdgeUs else {
            pipelineMessage = "切点太靠近片段两端，至少保留 0.2 秒"
            return
        }

        applyEdit { timeline in
            let first = Segment(
                id: seg.id,
                sourceStartUs: seg.sourceStartUs,
                sourceEndUs: cutUs,
                status: .keep,
                reason: seg.reason,
                layout: seg.layout ?? defaultLayout,
                audioFadeUs: seg.audioFadeUs ?? AppConstants.audioCrossfadeUs
            )
            let second = Segment(
                id: uniqueSegmentID(in: timeline.segments),
                sourceStartUs: cutUs,
                sourceEndUs: seg.sourceEndUs,
                status: .keep,
                reason: seg.reason,
                layout: seg.layout ?? defaultLayout,
                audioFadeUs: seg.audioFadeUs ?? AppConstants.audioCrossfadeUs
            )
            timeline.segments.replaceSubrange(index...index, with: [first, second])

            // 跨越新切点的缩放块按切点拆剪或剔除，确保每个 zoom 完整落在单一 keep 段内（EDLValidator 规则）。
            timeline.zooms = adjustZooms(timeline.zooms, splitAt: cutUs)
        }
    }

    /// 切换指定片段的剪除 / 保留状态，确保至少保留一个有效片段并自动剔除失效缩放。
    func toggleSegmentCut(segmentID: String) {
        guard let index = timeline.segments.firstIndex(where: { $0.id == segmentID }) else { return }
        if timeline.segments[index].status == .cut {
            restore(segmentID: segmentID)
            return
        }
        let keepCount = timeline.segments.filter { $0.status == .keep }.count
        guard keepCount > 1 else {
            pipelineMessage = "至少需保留一个片段，无法全部剪除"
            return
        }

        applyEdit { timeline in
            guard let targetIndex = timeline.segments.firstIndex(where: { $0.id == segmentID }) else { return }
            let targetRange = timeline.segments[targetIndex].range
            timeline.segments[targetIndex].status = .cut
            timeline.segments[targetIndex].layout = nil
            if timeline.segments[targetIndex].reason == nil {
                timeline.segments[targetIndex].reason = "手动剪除"
            }
            timeline.zooms.removeAll { zoom in
                zoom.range.overlaps(targetRange)
            }
        }
    }

    /// 在播放头所在的保留片段内插入一个新的缩放区间（默认 1.6×，最长 2.4 秒）。
    func addZoomAtPlayhead(scale: Double = AppConstants.zoomDefaultScale) {
        guard let keepSeg = timeline.segments.first(where: { $0.status == .keep && $0.range.contains(playheadUs) }) else {
            pipelineMessage = "请把播放头定位到保留片段内再添加缩放"
            return
        }
        let minZoomUs: Int64 = 300_000
        let segDuration = keepSeg.range.durationUs
        guard segDuration >= minZoomUs else {
            pipelineMessage = "当前片段过短（不足 0.3 秒），无法添加缩放"
            return
        }

        let targetDuration = min(AppConstants.zoomBookmarkDurationUs, segDuration)
        var startUs = playheadUs - targetDuration / 2
        startUs = max(keepSeg.sourceStartUs, min(startUs, keepSeg.sourceEndUs - targetDuration))
        let endUs = startUs + targetDuration
        let clampedScale = min(max(scale, AppConstants.zoomMinScale), SchemaLimits.scaleMax)

        applyEdit { timeline in
            let newZoom = Zoom(
                id: uniqueZoomID(in: timeline.zooms),
                sourceStartUs: startUs,
                sourceEndUs: endUs,
                targetPoint: TargetPoint(x: 0.5, y: 0.5),
                scale: clampedScale,
                easing: .spring
            )
            timeline.zooms.append(newZoom)
            timeline.zooms.sort { $0.sourceStartUs < $1.sourceStartUs }
        }
    }

    func deleteZoom(id: String) {
        applyEdit { timeline in
            timeline.zooms.removeAll { $0.id == id }
        }
    }

    func setZoomScale(id: String, scale: Double) {
        let clamped = min(max(scale, AppConstants.zoomMinScale), SchemaLimits.scaleMax)
        applyEdit { timeline in
            guard let idx = timeline.zooms.firstIndex(where: { $0.id == id }) else { return }
            timeline.zooms[idx].scale = clamped
        }
    }

    // MARK: - 内部辅助

    private func adjustZooms(_ zooms: [Zoom], splitAt cutUs: Int64) -> [Zoom] {
        let minSpanUs: Int64 = 200_000
        var updated: [Zoom] = []
        for zoom in zooms {
            if zoom.sourceStartUs < cutUs && zoom.sourceEndUs > cutUs {
                let leftDur = cutUs - zoom.sourceStartUs
                let rightDur = zoom.sourceEndUs - cutUs
                if leftDur >= minSpanUs {
                    updated.append(Zoom(
                        id: zoom.id,
                        sourceStartUs: zoom.sourceStartUs,
                        sourceEndUs: cutUs,
                        targetPoint: zoom.targetPoint,
                        scale: zoom.scale,
                        easing: zoom.easing
                    ))
                } else if rightDur >= minSpanUs {
                    updated.append(Zoom(
                        id: zoom.id,
                        sourceStartUs: cutUs,
                        sourceEndUs: zoom.sourceEndUs,
                        targetPoint: zoom.targetPoint,
                        scale: zoom.scale,
                        easing: zoom.easing
                    ))
                }
            } else {
                updated.append(zoom)
            }
        }
        return updated
    }

    private func uniqueSegmentID(in existing: [Segment]) -> String {
        var idx = existing.count + 1
        while existing.contains(where: { $0.id == String(format: "seg_%04d", idx) }) {
            idx += 1
        }
        return String(format: "seg_%04d", idx)
    }

    private func uniqueZoomID(in existing: [Zoom]) -> String {
        var idx = existing.count + 1
        while existing.contains(where: { $0.id == String(format: "zoom_%04d", idx) }) {
            idx += 1
        }
        return String(format: "zoom_%04d", idx)
    }
}
