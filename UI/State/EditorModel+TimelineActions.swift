import Foundation

/// 时间线与逐字稿手动剪辑操作（切分、剪除/恢复段落、缩放增删改长调点、单字修订）。
///
/// 全部剪辑经由 `applyEdit` 提交并由 `EDLValidator` 前置拦截，保留完整可撤销栈（D5 / D8）。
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
            timeline.zooms.removeAll { $0.range.overlaps(targetRange) }
        }
    }

    /// 在播放头所在的保留片段内插入一个新的缩放区间（默认 1.6×，最长 2.4 秒）。
    func addZoomAtPlayhead(scale: Double = AppConstants.zoomDefaultScale, target: TargetPoint = TargetPoint(x: 0.5, y: 0.5)) {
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
        let clampedTarget = clampedTargetPoint(target)
        let newID = uniqueZoomID(in: timeline.zooms)

        applyEdit { timeline in
            let newZoom = Zoom(
                id: newID,
                sourceStartUs: startUs,
                sourceEndUs: endUs,
                targetPoint: clampedTarget,
                scale: clampedScale,
                easing: .spring
            )
            timeline.zooms.append(newZoom)
            timeline.zooms.sort { $0.sourceStartUs < $1.sourceStartUs }
        }
        selectedZoomID = newID
    }

    /// 拖动缩放块左右边缘调整起止时长（钳制在所属 keep 段内，最小时长 300ms）。
    func previewResizeZoom(id: String, newStartUs: Int64?, newEndUs: Int64?) {
        guard let index = timeline.zooms.firstIndex(where: { $0.id == id }) else { return }
        let zoom = timeline.zooms[index]
        guard let container = timeline.segments.first(where: { $0.status == .keep && $0.range.contains(zoom.range) }) else {
            return
        }
        let minDurUs: Int64 = 300_000
        var startUs = newStartUs ?? zoom.sourceStartUs
        var endUs = newEndUs ?? zoom.sourceEndUs
        startUs = max(container.sourceStartUs, min(startUs, endUs - minDurUs))
        endUs = min(container.sourceEndUs, max(endUs, startUs + minDurUs))
        guard endUs - startUs >= minDurUs else { return }

        if startUs != zoom.sourceStartUs || endUs != zoom.sourceEndUs {
            timeline.zooms[index].sourceStartUs = startUs
            timeline.zooms[index].sourceEndUs = endUs
            onPlayheadOrStyleChanged?()
        }
    }

    /// 设置当前激活缩放（选中块或播放头命中块）的焦点坐标；若当前位置无缩放则原地新建一个。
    func setActiveZoomTarget(point: TargetPoint) {
        let clamped = clampedTargetPoint(point)
        if let selectedZoomID, timeline.zooms.contains(where: { $0.id == selectedZoomID }) {
            setZoomTarget(id: selectedZoomID, point: clamped)
            isPickingZoomTarget = false
            return
        }
        if let active = timeline.zooms.first(where: { $0.range.contains(playheadUs) }) {
            selectedZoomID = active.id
            setZoomTarget(id: active.id, point: clamped)
            isPickingZoomTarget = false
            return
        }
        addZoomAtPlayhead(scale: AppConstants.zoomDefaultScale, target: clamped)
        isPickingZoomTarget = false
    }

    func deleteZoom(id: String) {
        if selectedZoomID == id { selectedZoomID = nil }
        applyEdit { timeline in
            timeline.zooms.removeAll { $0.id == id }
        }
    }

    func setZoomScale(id: String, scale: Double) {
        let rounded = (scale * 10).rounded() / 10
        let clamped = min(max(rounded, AppConstants.zoomManualMinScale), AppConstants.zoomMaxScale)
        applyEdit { timeline in
            guard let idx = timeline.zooms.firstIndex(where: { $0.id == id }) else { return }
            timeline.zooms[idx].scale = clamped
        }
    }

    /// 按步长缩小（`direction < 0`）或放大（`direction > 0`）指定缩放；每次点击只留一次撤销快照。
    /// 缩小到 ≤ 1.0× 时直接移除该缩放块，使画面恢复原大小（同样支持 ⌘Z 撤销）。
    func stepZoomScale(id: String, direction: Int) {
        guard let zoom = timeline.zooms.first(where: { $0.id == id }) else { return }
        let delta = AppConstants.zoomScaleStep * Double(direction.signum())
        let nextScale = ((zoom.scale + delta) * 10).rounded() / 10
        if direction < 0 && nextScale <= AppConstants.zoomMinScale + 0.001 {
            deleteZoom(id: id)
            return
        }
        setZoomScale(id: id, scale: nextScale)
    }

    /// 播放头处已有缩放则放大一档；否则在播放头处新增缩放。
    func zoomInOrAddAtPlayhead() {
        if let current = timeline.zooms.first(where: { $0.range.contains(playheadUs) }) {
            selectedZoomID = current.id
            stepZoomScale(id: current.id, direction: 1)
        } else {
            addZoomAtPlayhead()
        }
    }

    /// 当前可编辑的缩放：优先已选中的缩放块，其次播放头所在的缩放块。
    var activeZoom: Zoom? {
        if let selectedZoomID, let zoom = timeline.zooms.first(where: { $0.id == selectedZoomID }) {
            return zoom
        }
        return timeline.zooms.first(where: { $0.range.contains(playheadUs) })
    }

    /// 手动订正单个识别词并原子写盘到 `transcript.json`（纳入撤销栈并立即刷新字幕预览）。
    func renameWord(at index: Int, to rawText: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.indices.contains(index), !trimmed.isEmpty else { return }
        let existing = transcript.words[index]
        guard trimmed != existing.text else { return }

        let previous = transcript
        var updated = transcript
        updated.words[index] = Word(
            text: trimmed,
            startUs: existing.startUs,
            endUs: existing.endUs,
            confidence: existing.confidence
        )
        if let snapshotStore {
            guard persistTranscriptToDisk(updated) else { return }
            undoJournal.append(.transcriptDisk(before: previous, after: updated))
            redoJournal.removeAll()
            snapshotStore.clearRedoHistory()
        } else {
            undoJournal.append(.memory(Snapshot(timeline: timeline, style: style, transcript: previous)))
            redoJournal.removeAll()
        }
        setTranscriptSilently(updated)
        onPlayheadOrStyleChanged?()
    }

    func clampAndMoveZoom(id: String, toStartUs: Int64, in timeline: inout Timeline) {
        guard let index = timeline.zooms.firstIndex(where: { $0.id == id }) else { return }
        let zoom = timeline.zooms[index]
        let duration = zoom.sourceEndUs - zoom.sourceStartUs
        let fittingKeeps = timeline.segments.filter {
            $0.status == .keep && $0.range.durationUs >= duration
        }
        let targetKeep = fittingKeeps.min(by: { lhs, rhs in
            distanceToKeep(toStartUs, duration: duration, keep: lhs.range)
                < distanceToKeep(toStartUs, duration: duration, keep: rhs.range)
        })
        let start: Int64
        if let keep = targetKeep?.range {
            start = min(max(keep.startUs, toStartUs), keep.endUs - duration)
        } else {
            start = min(max(0, toStartUs), max(0, project.sourceDurationUs - duration))
        }
        timeline.zooms[index].sourceStartUs = start
        timeline.zooms[index].sourceEndUs = start + duration
    }

    private func distanceToKeep(_ startUs: Int64, duration: Int64, keep: TimeRange) -> Int64 {
        let maxStart = keep.endUs - duration
        if startUs < keep.startUs { return keep.startUs - startUs }
        if startUs > maxStart { return startUs - maxStart }
        return 0
    }

    // MARK: - 内部辅助

    private func clampedTargetPoint(_ point: TargetPoint) -> TargetPoint {
        TargetPoint(
            x: min(max(SchemaLimits.targetPointMin, point.x), SchemaLimits.targetPointMax),
            y: min(max(SchemaLimits.targetPointMin, point.y), SchemaLimits.targetPointMax)
        )
    }

    private func adjustZooms(_ zooms: [Zoom], splitAt cutUs: Int64) -> [Zoom] {
        let minSpanUs: Int64 = 200_000
        var updated: [Zoom] = []
        for zoom in zooms {
            if zoom.sourceStartUs < cutUs && zoom.sourceEndUs > cutUs {
                if cutUs - zoom.sourceStartUs >= minSpanUs {
                    updated.append(Zoom(
                        id: zoom.id,
                        sourceStartUs: zoom.sourceStartUs,
                        sourceEndUs: cutUs,
                        targetPoint: zoom.targetPoint,
                        scale: zoom.scale,
                        easing: zoom.easing
                    ))
                } else if zoom.sourceEndUs - cutUs >= minSpanUs {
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
