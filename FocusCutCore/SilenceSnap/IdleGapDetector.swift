import Foundation

/// 检出的一段既无操作又无口播的空闲时间段。
public struct IdleGap: Codable, Equatable, Sendable {

    public let startUs: Int64
    public let endUs: Int64
    public let cutStartUs: Int64
    public let cutEndUs: Int64
    public let savedUs: Int64

    public init(startUs: Int64, endUs: Int64, cutStartUs: Int64, cutEndUs: Int64) {
        self.startUs = startUs
        self.endUs = endUs
        self.cutStartUs = cutStartUs
        self.cutEndUs = cutEndUs
        self.savedUs = max(0, cutEndUs - cutStartUs)
    }
}

/// 无操作空档自动检测与裁剪器（严格遵守 D2 微秒 / D7 不切词 / D8 校验前置）。
public enum IdleGapDetector {

    /// 检测所有既无鼠标/键盘活跃操作又无口播词的长空档。
    public static func detect(
        sourceDurationUs: Int64,
        mouseEvents: [MouseEvent],
        words: [Word],
        thresholdUs: Int64 = AppConstants.idleGapMinDurationUs,
        keepPaddingUs: Int64 = AppConstants.idleGapKeepPaddingUs
    ) -> [IdleGap] {
        guard sourceDurationUs > 0 else { return [] }

        var activeIntervals: [TimeRange] = []
        let eventPad: Int64 = 250_000

        // 1. 所有口播词区间均视为活跃（严禁切词，D7）。
        for word in words {
            let s = max(0, min(sourceDurationUs, word.startUs))
            let e = max(0, min(sourceDurationUs, word.endUs))
            if s < e {
                activeIntervals.append(TimeRange(startUs: s, endUs: e))
            }
        }

        // 2. 鼠标点击/滚动/按键/打点及明显光标移动均视为活跃。
        let sortedEvents = mouseEvents.sorted { $0.tUs < $1.tUs }
        var lastMove: MouseEvent?
        for event in sortedEvents {
            let isSignificant: Bool
            switch event.type {
            case .leftDown, .leftUp, .scroll, .keyDown, .zoomBookmark:
                isSignificant = true
                lastMove = event
            case .move:
                if let prev = lastMove {
                    isSignificant = hypot(event.x - prev.x, event.y - prev.y) >= 0.015
                } else {
                    isSignificant = true
                }
                if isSignificant {
                    lastMove = event
                }
            }
            if isSignificant {
                let s = max(0, min(sourceDurationUs, event.tUs - eventPad))
                let e = max(0, min(sourceDurationUs, event.tUs + eventPad))
                if s < e {
                    activeIntervals.append(TimeRange(startUs: s, endUs: e))
                }
            }
        }

        let mergedActive = merge(activeIntervals)
        var rawGaps: [TimeRange] = []
        var cursor: Int64 = 0

        for interval in mergedActive {
            if interval.startUs > cursor {
                rawGaps.append(TimeRange(startUs: cursor, endUs: interval.startUs))
            }
            cursor = max(cursor, interval.endUs)
        }
        if cursor < sourceDurationUs {
            rawGaps.append(TimeRange(startUs: cursor, endUs: sourceDurationUs))
        }

        let pad = max(0, keepPaddingUs)
        return rawGaps.compactMap { gap in
            guard gap.durationUs >= thresholdUs else { return nil }
            let cutStart = gap.startUs + pad
            let cutEnd = gap.endUs - pad
            guard cutStart < cutEnd else { return nil }
            return IdleGap(
                startUs: gap.startUs,
                endUs: gap.endUs,
                cutStartUs: cutStart,
                cutEndUs: cutEnd
            )
        }
    }

    /// 在保留既有 `cut` 段的前提下叠加无操作空档删减，输出连续合法 `Timeline`。
    public static func buildTimeline(
        sourceDurationUs: Int64,
        baseTimeline: Timeline,
        mouseEvents: [MouseEvent],
        words: [Word],
        silences: [Silence],
        thresholdUs: Int64 = AppConstants.idleGapMinDurationUs,
        keepPaddingUs: Int64 = AppConstants.idleGapKeepPaddingUs,
        defaultLayout: Layout = .macWithPip
    ) -> (timeline: Timeline, gaps: [IdleGap]) {
        guard sourceDurationUs > 0 else { return (baseTimeline, []) }

        let gaps = detect(
            sourceDurationUs: sourceDurationUs,
            mouseEvents: mouseEvents,
            words: words,
            thresholdUs: thresholdUs,
            keepPaddingUs: keepPaddingUs
        )
        guard !gaps.isEmpty else { return (baseTimeline, []) }

        var cuts: [(range: TimeRange, reason: String)] = baseTimeline.segments
            .filter { $0.status == .cut && $0.range.isOrdered }
            .map { ($0.range, $0.reason ?? "已删除") }

        for gap in gaps {
            var cutStart = gap.cutStartUs
            var cutEnd = gap.cutEndUs
            // 若间隙附近存在静音中点且不侵入保护词，轻度对齐到静音区间内。
            if case .snapped(let snappedStart, _) = CutSnapper.snap(
                candidateUs: cutStart,
                silences: silences,
                protectedWords: words,
                searchRadiusUs: 120_000
            ), snappedStart >= gap.startUs && snappedStart < cutEnd {
                cutStart = snappedStart
            }
            if case .snapped(let snappedEnd, _) = CutSnapper.snap(
                candidateUs: cutEnd,
                silences: silences,
                protectedWords: words,
                searchRadiusUs: 120_000
            ), snappedEnd > cutStart && snappedEnd <= gap.endUs {
                cutEnd = snappedEnd
            }
            let seconds = Double(cutEnd - cutStart) / 1_000_000.0
            cuts.append((
                TimeRange(startUs: cutStart, endUs: cutEnd),
                String(format: "自动删除 %.1fs 无操作空档", seconds)
            ))
        }

        let sortedCuts = cuts.sorted { $0.range.startUs < $1.range.startUs }
        var mergedCuts: [(range: TimeRange, reason: String)] = []
        for item in sortedCuts {
            guard item.range.isOrdered else { continue }
            if let last = mergedCuts.last, item.range.startUs <= last.range.endUs {
                mergedCuts[mergedCuts.count - 1] = (
                    TimeRange(startUs: last.range.startUs, endUs: max(last.range.endUs, item.range.endUs)),
                    last.reason
                )
            } else {
                mergedCuts.append(item)
            }
        }

        var segments: [Segment] = []
        var cursor: Int64 = 0
        var seq = 1
        func nextID() -> String {
            defer { seq += 1 }
            return String(format: "seg_%04d", seq)
        }

        for cut in mergedCuts {
            let s = max(cursor, min(sourceDurationUs, cut.range.startUs))
            let e = max(s, min(sourceDurationUs, cut.range.endUs))
            guard s < e else { continue }
            if s > cursor {
                segments.append(Segment(
                    id: nextID(),
                    sourceStartUs: cursor,
                    sourceEndUs: s,
                    status: .keep,
                    reason: "保留片段",
                    layout: defaultLayout,
                    audioFadeUs: AppConstants.audioCrossfadeUs
                ))
            }
            segments.append(Segment(
                id: nextID(),
                sourceStartUs: s,
                sourceEndUs: e,
                status: .cut,
                reason: cut.reason
            ))
            cursor = e
        }
        if cursor < sourceDurationUs {
            segments.append(Segment(
                id: nextID(),
                sourceStartUs: cursor,
                sourceEndUs: sourceDurationUs,
                status: .keep,
                reason: segments.isEmpty ? "完整片段" : "保留片段",
                layout: defaultLayout,
                audioFadeUs: AppConstants.audioCrossfadeUs
            ))
        }

        let keepRanges = segments.filter { $0.status == .keep }.map(\.range)
        let preservedZooms = baseTimeline.zooms.filter { zoom in
            keepRanges.contains { $0.contains(zoom.range) }
        }
        let candidate = Timeline(
            schemaVersion: AppConstants.schemaVersion,
            segments: segments,
            zooms: preservedZooms
        )
        let validation = EDLValidator.validate(timeline: candidate, sourceDurationUs: sourceDurationUs)
        guard validation.isValid else {
            return (baseTimeline, [])
        }
        return (candidate, gaps)
    }

    private static func merge(_ ranges: [TimeRange]) -> [TimeRange] {
        let sorted = ranges.filter(\.isOrdered).sorted { $0.startUs < $1.startUs }
        guard let first = sorted.first else { return [] }
        var result = [first]
        for item in sorted.dropFirst() {
            if let last = result.last, item.startUs <= last.endUs {
                result[result.count - 1] = TimeRange(startUs: last.startUs, endUs: max(last.endUs, item.endUs))
            } else {
                result.append(item)
            }
        }
        return result
    }
}
