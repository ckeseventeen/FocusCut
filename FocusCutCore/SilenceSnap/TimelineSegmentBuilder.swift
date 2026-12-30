import Foundation

/// 保留既有片段布局与淡入淡出参数的公共区间合并、重建与二分查找工具。
public enum TimelineSegmentBuilder {

    /// 过滤有效区间并按起点排序，合并重叠或首尾相接的剪除区间（保留较早的删除原因）。
    public static func mergeCutIntervals(
        _ raw: [(range: TimeRange, reason: String)]
    ) -> [(range: TimeRange, reason: String)] {
        let sorted = raw
            .filter { $0.range.isOrdered }
            .sorted { $0.range.startUs < $1.range.startUs }
        guard let first = sorted.first else { return [] }

        var merged = [first]
        for item in sorted.dropFirst() {
            let idx = merged.count - 1
            if item.range.startUs <= merged[idx].range.endUs {
                merged[idx] = (
                    TimeRange(
                        startUs: merged[idx].range.startUs,
                        endUs: max(merged[idx].range.endUs, item.range.endUs)
                    ),
                    merged[idx].reason
                )
            } else {
                merged.append(item)
            }
        }
        return merged
    }

    /// 依据合并后的剪除区间构建连续无空洞的段落列表，尽量继承 `baseKeepSegments` 的布局、原因与淡入淡出。
    public static func buildSegments(
        cuts: [(range: TimeRange, reason: String)],
        baseKeepSegments: [Segment],
        sourceDurationUs: Int64,
        defaultLayout: Layout
    ) -> [Segment] {
        var segments: [Segment] = []
        var cursor: Int64 = 0
        var seq = 1
        let sortedBaseKeeps = baseKeepSegments
            .filter { $0.status == .keep && $0.range.isOrdered }
            .sorted { $0.sourceStartUs < $1.sourceStartUs }

        func nextID() -> String {
            defer { seq += 1 }
            return String(format: "seg_%04d", seq)
        }

        func appendKeepRange(from rangeStart: Int64, to rangeEnd: Int64) {
            guard rangeStart < rangeEnd else { return }
            var subCursor = rangeStart
            for base in sortedBaseKeeps {
                guard base.sourceEndUs > subCursor, base.sourceStartUs < rangeEnd else { continue }
                let overlapStart = max(subCursor, base.sourceStartUs)
                let overlapEnd = min(rangeEnd, base.sourceEndUs)
                if overlapStart > subCursor {
                    segments.append(Segment(
                        id: nextID(),
                        sourceStartUs: subCursor,
                        sourceEndUs: overlapStart,
                        status: .keep,
                        reason: "保留内容",
                        layout: defaultLayout,
                        audioFadeUs: AppConstants.audioCrossfadeUs
                    ))
                }
                if overlapStart < overlapEnd {
                    segments.append(Segment(
                        id: nextID(),
                        sourceStartUs: overlapStart,
                        sourceEndUs: overlapEnd,
                        status: .keep,
                        reason: base.reason ?? "保留内容",
                        layout: base.layout ?? defaultLayout,
                        audioFadeUs: base.audioFadeUs ?? AppConstants.audioCrossfadeUs
                    ))
                    subCursor = overlapEnd
                }
            }
            if subCursor < rangeEnd {
                segments.append(Segment(
                    id: nextID(),
                    sourceStartUs: subCursor,
                    sourceEndUs: rangeEnd,
                    status: .keep,
                    reason: segments.isEmpty ? "完整片段" : "保留内容",
                    layout: defaultLayout,
                    audioFadeUs: AppConstants.audioCrossfadeUs
                ))
            }
        }

        for cut in cuts {
            let start = max(cursor, min(sourceDurationUs, cut.range.startUs))
            let end = max(start, min(sourceDurationUs, cut.range.endUs))
            guard start < end else { continue }
            if start > cursor {
                appendKeepRange(from: cursor, to: start)
                cursor = start
            }
            segments.append(Segment(
                id: nextID(),
                sourceStartUs: start,
                sourceEndUs: end,
                status: .cut,
                reason: cut.reason
            ))
            cursor = end
        }

        if cursor < sourceDurationUs {
            appendKeepRange(from: cursor, to: sourceDurationUs)
        }

        return segments
    }

    /// 在按 `sourceStartUs` 单调排列的段落中二分查找覆盖 `sourceUs` 的段落；若未排序则退回线性查找。
    public static func segment(atSourceUs sourceUs: Int64, in segments: [Segment]) -> Segment? {
        guard !segments.isEmpty else { return nil }
        var isSorted = true
        for idx in 1..<segments.count {
            if segments[idx].sourceStartUs < segments[idx - 1].sourceStartUs {
                isSorted = false
                break
            }
        }
        guard isSorted else {
            return segments.first { $0.range.contains(sourceUs) }
        }

        var low = 0
        var high = segments.count - 1
        var candidate = -1
        while low <= high {
            let mid = low + (high - low) / 2
            if segments[mid].sourceStartUs <= sourceUs {
                candidate = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        guard candidate >= 0 else { return nil }
        var idx = candidate
        while idx >= 0 {
            let seg = segments[idx]
            if seg.range.contains(sourceUs) {
                return seg
            }
            if seg.sourceEndUs <= sourceUs {
                break
            }
            idx -= 1
        }
        return nil
    }
}
