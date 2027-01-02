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

        var baseKeepIdx = 0

        func appendKeepRange(from rangeStart: Int64, to rangeEnd: Int64) {
            guard rangeStart < rangeEnd else { return }
            var subCursor = rangeStart
            while baseKeepIdx < sortedBaseKeeps.count && sortedBaseKeeps[baseKeepIdx].sourceEndUs <= subCursor {
                baseKeepIdx += 1
            }
            var scanIdx = baseKeepIdx
            while scanIdx < sortedBaseKeeps.count {
                let base = sortedBaseKeeps[scanIdx]
                if base.sourceStartUs >= rangeEnd {
                    break
                }
                if base.sourceEndUs <= subCursor {
                    scanIdx += 1
                    baseKeepIdx = scanIdx
                    continue
                }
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
                if base.sourceEndUs <= rangeEnd {
                    scanIdx += 1
                    baseKeepIdx = scanIdx
                } else {
                    break
                }
            }
            if subCursor < rangeEnd {
                let isWholeTimeline = cuts.isEmpty && subCursor == 0 && rangeEnd == sourceDurationUs
                segments.append(Segment(
                    id: nextID(),
                    sourceStartUs: subCursor,
                    sourceEndUs: rangeEnd,
                    status: .keep,
                    reason: isWholeTimeline ? "完整片段" : "保留内容",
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

    /// 播放头推进结果（供预览播放器跳过任意长度的 `.cut` 区间）。
    public enum PlaybackStepResult: Equatable, Sendable {
        case advance(Int64)
        case reachedEnd(restartUs: Int64)
        case noKeepSegments
    }

    /// 计算从 `currentUs` 前进 `deltaUs` 后的播放头位置：若跨越或落入任意 `.cut` 段（即使短于 `deltaUs`），直接跳至下一 `.keep` 段起点。
    public static func nextPlayhead(
        from currentUs: Int64,
        deltaUs: Int64,
        in segments: [Segment],
        sourceDurationUs: Int64
    ) -> PlaybackStepResult {
        guard let firstKeep = segments.first(where: { $0.status == .keep && $0.range.isOrdered }),
              let lastKeep = segments.last(where: { $0.status == .keep && $0.range.isOrdered }) else {
            return .noKeepSegments
        }
        let nextUs = currentUs + max(0, deltaUs)
        if nextUs >= lastKeep.sourceEndUs || nextUs >= sourceDurationUs {
            return .reachedEnd(restartUs: firstKeep.sourceStartUs)
        }
        var scanIdx = 0
        if let covering = segmentIndex(atSourceUs: currentUs, in: segments) {
            scanIdx = covering
        } else if currentUs > 0 {
            var low = 0
            var high = segments.count
            while low < high {
                let mid = low + (high - low) / 2
                if segments[mid].sourceEndUs <= currentUs {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            scanIdx = low
        }
        for cutIdx in scanIdx..<segments.count {
            let seg = segments[cutIdx]
            if seg.sourceStartUs > nextUs { break }
            if seg.status == .cut && seg.range.isOrdered && seg.sourceEndUs > currentUs && seg.sourceStartUs <= nextUs {
                if let nextKeep = segments.dropFirst(cutIdx + 1).first(where: { $0.status == .keep && $0.range.isOrdered }) {
                    return .advance(nextKeep.sourceStartUs)
                }
                return .reachedEnd(restartUs: firstKeep.sourceStartUs)
            }
        }
        return .advance(nextUs)
    }

    /// 在已排序、不重叠的段落中以纯 O(log N) 二分查找覆盖 `sourceUs` 的段落索引；调用方传入未排序列表时可设 `assumeSorted: false`。
    public static func segmentIndex(
        atSourceUs sourceUs: Int64,
        in segments: [Segment],
        assumeSorted: Bool = true
    ) -> Int? {
        guard !segments.isEmpty else { return nil }
        guard assumeSorted else {
            return segments.firstIndex { $0.range.contains(sourceUs) }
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
        guard candidate >= 0, segments[candidate].range.contains(sourceUs) else {
            return nil
        }
        return candidate
    }

    /// 在按 `sourceStartUs` 单调排列的段落中二分查找覆盖 `sourceUs` 的段落。
    public static func segment(
        atSourceUs sourceUs: Int64,
        in segments: [Segment],
        assumeSorted: Bool = true
    ) -> Segment? {
        guard let index = segmentIndex(atSourceUs: sourceUs, in: segments, assumeSorted: assumeSorted) else {
            return nil
        }
        return segments[index]
    }
}
