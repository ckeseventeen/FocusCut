import Foundation

/// 基于鼠标点击与快捷键打点的自动缩放区间生成器（T-03 / B3）。
public enum ZoomClusterer {

    /// 从鼠标与快捷键事件流生成缩放区间列表。
    ///
    /// - Parameters:
    ///   - events: 采集到的 `MouseEvent` 列表。
    ///   - sourceDurationUs: 源素材总时长（微秒）。
    ///   - keepRanges: 若提供，保证输出的所有缩放区间严格落在这些 `keep` 段内部（满足 D8）。
    ///   - scale: 默认缩放倍数（默认取 `AppConstants.zoomDefaultScale`）。
    /// - Returns: 合并过近间隔后、按时间升序的 `[Zoom]` 列表。
    public static func generateZooms(
        from events: [MouseEvent],
        sourceDurationUs: Int64,
        keepRanges: [TimeRange]? = nil,
        scale: Double = AppConstants.zoomDefaultScale,
        portraitAvoidance: PortraitAvoidance? = nil
    ) -> [Zoom] {
        guard sourceDurationUs > 0 else { return [] }

        let rawTriggers = events
            .filter { $0.type == .leftDown || $0.type == .zoomBookmark }
            .sorted { $0.tUs < $1.tUs }

        struct TaggedTrigger {
            let event: MouseEvent
            let keepIndex: Int?
        }

        let triggers: [TaggedTrigger]
        if let keepRanges {
            triggers = rawTriggers.compactMap { event in
                guard let keepIndex = keepRanges.firstIndex(where: { $0.contains(event.tUs) }) else {
                    return nil
                }
                return TaggedTrigger(event: event, keepIndex: keepIndex)
            }
        } else {
            triggers = rawTriggers.map { TaggedTrigger(event: $0, keepIndex: nil) }
        }

        guard !triggers.isEmpty else { return [] }

        let clampedScale = min(max(scale, AppConstants.zoomMinScale), AppConstants.zoomMaxScale)

        // 1. 时空聚类：相邻触发时间差 ≤ 600ms 且归一化距离 ≤ 0.06 且属于同一 keep 段时归为同一簇。
        struct Cluster {
            var events: [MouseEvent]
            var keepIndex: Int?
            var centroid: TargetPoint {
                let count = Double(events.count)
                let sumX = events.reduce(0.0) { $0 + $1.x }
                let sumY = events.reduce(0.0) { $0 + $1.y }
                return TargetPoint(
                    x: min(max(SchemaLimits.targetPointMin, sumX / count), SchemaLimits.targetPointMax),
                    y: min(max(SchemaLimits.targetPointMin, sumY / count), SchemaLimits.targetPointMax)
                )
            }
            var interval: TimeRange {
                let first = events[0]
                let last = events[events.count - 1]
                let isBookmarkOnly = events.allSatisfy { $0.type == .zoomBookmark }
                let start = max(0, first.tUs - AppConstants.zoomTransitionUs)
                let rawEnd = isBookmarkOnly
                    ? (last.tUs + AppConstants.zoomBookmarkDurationUs - AppConstants.zoomTransitionUs)
                    : (last.tUs + AppConstants.zoomHoldPaddingUs)
                return TimeRange(startUs: start, endUs: rawEnd)
            }
        }

        var clusters: [Cluster] = []
        for tagged in triggers {
            let event = tagged.event
            if let lastIdx = clusters.indices.last,
               clusters[lastIdx].keepIndex == tagged.keepIndex,
               let prevEvent = clusters[lastIdx].events.last,
               event.type != .zoomBookmark && prevEvent.type != .zoomBookmark,
               event.tUs - prevEvent.tUs <= AppConstants.zoomClusterWindowUs,
               hypot(event.x - prevEvent.x, event.y - prevEvent.y) <= AppConstants.zoomClusterRadius {
                clusters[lastIdx].events.append(event)
            } else {
                clusters.append(Cluster(events: [event], keepIndex: tagged.keepIndex))
            }
        }

        // 2. 转成区间并钳制到 [0, sourceDurationUs]，同时合并同段内间隔 < zoomMinGapUs 的区间避免抖动。
        struct Candidate {
            var startUs: Int64
            var endUs: Int64
            var target: TargetPoint
            var weight: Int
            var keepIndex: Int?
        }

        var candidates: [Candidate] = []
        for cluster in clusters {
            let range = cluster.interval
            let s = max(0, min(sourceDurationUs, range.startUs))
            let e = max(0, min(sourceDurationUs, range.endUs))
            guard s < e else { continue }

            let centroid = cluster.centroid
            let count = cluster.events.count
            if let lastIdx = candidates.indices.last,
               candidates[lastIdx].keepIndex == cluster.keepIndex,
               s - candidates[lastIdx].endUs < AppConstants.zoomMinGapUs {
                let prev = candidates[lastIdx]
                let totalWeight = prev.weight + count
                let mergedTarget = TargetPoint(
                    x: (prev.target.x * Double(prev.weight) + centroid.x * Double(count)) / Double(totalWeight),
                    y: (prev.target.y * Double(prev.weight) + centroid.y * Double(count)) / Double(totalWeight)
                )
                candidates[lastIdx] = Candidate(
                    startUs: prev.startUs,
                    endUs: max(prev.endUs, e),
                    target: mergedTarget,
                    weight: totalWeight,
                    keepIndex: prev.keepIndex
                )
            } else {
                candidates.append(Candidate(
                    startUs: s,
                    endUs: e,
                    target: centroid,
                    weight: count,
                    keepIndex: cluster.keepIndex
                ))
            }
        }

        // 3. 若指定了 keepRanges，确保每个 zoom 严格落在其所属的单个 keep 段内；
        //    若指定了 portraitAvoidance，自动把落入人像画中画遮挡区的焦点平滑推离。
        var finalZooms: [Zoom] = []
        var counter = 1

        for candidate in candidates {
            let range = TimeRange(startUs: candidate.startUs, endUs: candidate.endUs)
            let adjustedTarget = adjustTarget(candidate.target, avoiding: portraitAvoidance)
            if let keepRanges, let keepIndex = candidate.keepIndex {
                let keep = keepRanges[keepIndex]
                let clippedStart = max(range.startUs, keep.startUs)
                let clippedEnd = min(range.endUs, keep.endUs)
                guard clippedStart < clippedEnd else { continue }
                finalZooms.append(Zoom(
                    id: String(format: "zoom_%04d", counter),
                    sourceStartUs: clippedStart,
                    sourceEndUs: clippedEnd,
                    targetPoint: adjustedTarget,
                    scale: clampedScale,
                    easing: .spring
                ))
                counter += 1
            } else {
                finalZooms.append(Zoom(
                    id: String(format: "zoom_%04d", counter),
                    sourceStartUs: range.startUs,
                    sourceEndUs: range.endUs,
                    targetPoint: adjustedTarget,
                    scale: clampedScale,
                    easing: .spring
                ))
                counter += 1
            }
        }

        return finalZooms
    }

    /// 人像画中画避让配置（供智能构图防止缩放后摄像头遮挡操作焦点）。
    public struct PortraitAvoidance: Equatable, Sendable {
        public let corner: String
        public let normalizedWidth: Double
        public let normalizedHeight: Double

        public init(corner: String, portraitScale: Double, portraitShape: String = "circle") {
            self.corner = corner
            let h = min(max(portraitScale, AppConstants.portraitMinScale), AppConstants.portraitMaxScale)
            let w = portraitShape == "circle" ? (h * 9.0 / 16.0) : (h * 4.0 / 3.0 * 9.0 / 16.0)
            self.normalizedHeight = h + AppConstants.zoomPortraitAvoidPadding
            self.normalizedWidth = w + AppConstants.zoomPortraitAvoidPadding
        }

        public static func from(style: Style) -> PortraitAvoidance? {
            guard style.portraitMode != "off" else { return nil }
            return PortraitAvoidance(
                corner: style.portraitCorner,
                portraitScale: style.portraitScale,
                portraitShape: style.portraitShape
            )
        }
    }

    private static func adjustTarget(
        _ point: TargetPoint,
        avoiding avoidance: PortraitAvoidance?
    ) -> TargetPoint {
        guard let avoidance else { return point }
        let margin = 0.055
        let w = avoidance.normalizedWidth
        let h = avoidance.normalizedHeight

        let minX: Double
        let maxX: Double
        let minY: Double
        let maxY: Double
        switch avoidance.corner {
        case "top_left":
            minX = margin; maxX = min(1.0, margin + w)
            minY = margin; maxY = min(1.0, margin + h)
        case "top_right":
            minX = max(0.0, 1.0 - margin - w); maxX = 1.0 - margin
            minY = margin; maxY = min(1.0, margin + h)
        case "center_left":
            minX = margin; maxX = min(1.0, margin + w)
            minY = max(0.0, 0.5 - h * 0.5); maxY = min(1.0, 0.5 + h * 0.5)
        case "center_right":
            minX = max(0.0, 1.0 - margin - w); maxX = 1.0 - margin
            minY = max(0.0, 0.5 - h * 0.5); maxY = min(1.0, 0.5 + h * 0.5)
        case "bottom_left":
            minX = margin; maxX = min(1.0, margin + w)
            minY = max(0.0, 1.0 - margin - h); maxY = 1.0 - margin
        default:
            minX = max(0.0, 1.0 - margin - w); maxX = 1.0 - margin
            minY = max(0.0, 1.0 - margin - h); maxY = 1.0 - margin
        }

        guard point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY else {
            return point
        }

        // 始终向画布中心安全区推离，避免把缩放焦点推向屏幕边缘留白。
        var nx = point.x
        var ny = point.y
        let preferLeft = avoidance.corner.hasSuffix("right")
        let preferUp = avoidance.corner.hasPrefix("bottom")
        let horizDist = preferLeft ? abs(point.x - minX) : abs(maxX - point.x)
        let vertDist = preferUp ? abs(point.y - minY) : abs(maxY - point.y)

        if avoidance.corner.hasPrefix("center") || horizDist <= vertDist {
            nx = preferLeft ? (minX - 0.02) : (maxX + 0.02)
        } else {
            ny = preferUp ? (minY - 0.02) : (maxY + 0.02)
        }

        return TargetPoint(
            x: min(max(SchemaLimits.targetPointMin, nx), SchemaLimits.targetPointMax),
            y: min(max(SchemaLimits.targetPointMin, ny), SchemaLimits.targetPointMax)
        )
    }
}
