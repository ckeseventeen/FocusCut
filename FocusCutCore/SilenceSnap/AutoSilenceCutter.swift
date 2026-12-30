import Foundation

/// 无 LLM 一键去静音生成器（B3 增强，遵守 D7 / D8）。
///
/// 不依赖云端大模型，直接依据 `SilenceDetector` 检出的长静音段生成可过校验的 EDL：
/// 保留足够自然气口与相邻保留词硬边界，其余保持连续无空洞。
public enum AutoSilenceCutter {

    /// 根据静音段和源时长生成去静音 `Timeline`。
    ///
    /// - Parameters:
    ///   - sourceDurationUs: 源素材总时长（微秒）。
    ///   - silences: 检出的静音段列表。
    ///   - words: 保留词（用于防止切点吃进字边缘）。
    ///   - minCutSilenceUs: 触发剪除的最短静音长度（默认 900ms）。
    ///   - breathUs: 每处剪除两端的总气口留白（默认 160ms）。
    ///   - defaultLayout: keep 段的默认布局。
    /// - Returns: 保证通过 `EDLValidator` 的完整连续 `Timeline`。
    public static func buildTimeline(
        sourceDurationUs: Int64,
        silences: [Silence],
        words: [Word] = [],
        minCutSilenceUs: Int64 = AppConstants.autoCutMinSilenceUs,
        breathUs: Int64 = AppConstants.breathDefaultUs,
        defaultLayout: Layout = .macWithPip,
        baseTimeline: Timeline? = nil
    ) -> Timeline {
        guard sourceDurationUs > 0 else {
            return baseTimeline ?? Timeline(schemaVersion: AppConstants.schemaVersion, segments: [], zooms: [])
        }

        let halfBreath = max(0, breathUs / 2)
        var cutRanges: [TimeRange] = []

        for silence in silences.sorted(by: { $0.startUs < $1.startUs }) {
            let clampedStart = max(0, silence.startUs)
            let clampedEnd = min(sourceDurationUs, silence.endUs)
            guard clampedEnd - clampedStart >= minCutSilenceUs else { continue }

            // 以保留词 ASR 边界作为硬保护：把静音区间减去全部重叠保留词后拆分安全子段（D7）。
            var clearIntervals: [TimeRange] = [TimeRange(startUs: clampedStart, endUs: clampedEnd)]
            for word in words {
                guard word.endUs > clampedStart, word.startUs < clampedEnd else { continue }
                var nextIntervals: [TimeRange] = []
                for interval in clearIntervals {
                    if word.endUs <= interval.startUs || word.startUs >= interval.endUs {
                        nextIntervals.append(interval)
                    } else {
                        if word.startUs > interval.startUs {
                            nextIntervals.append(TimeRange(startUs: interval.startUs, endUs: word.startUs))
                        }
                        if word.endUs < interval.endUs {
                            nextIntervals.append(TimeRange(startUs: word.endUs, endUs: interval.endUs))
                        }
                    }
                }
                clearIntervals = nextIntervals
                if clearIntervals.isEmpty { break }
            }

            for interval in clearIntervals {
                guard interval.durationUs >= minCutSilenceUs else { continue }
                let cutStart = interval.startUs + halfBreath
                let cutEnd = interval.endUs - halfBreath
                if cutStart < cutEnd {
                    let candidate = TimeRange(startUs: cutStart, endUs: cutEnd)
                    if let last = cutRanges.last, last.endUs >= candidate.startUs {
                        cutRanges[cutRanges.count - 1] = TimeRange(
                            startUs: last.startUs,
                            endUs: max(last.endUs, candidate.endUs)
                        )
                    } else {
                        cutRanges.append(candidate)
                    }
                }
            }
        }

        let newSilenceCuts: [(range: TimeRange, reason: String)] = cutRanges.map { cut in
            (cut, String(format: "自动删减 %.1fs 静音", Double(cut.durationUs) / 1_000_000.0))
        }

        if let base = baseTimeline {
            guard !newSilenceCuts.isEmpty else { return base }
            var combined = base.segments
                .filter { $0.status == .cut && $0.range.isOrdered }
                .map { ($0.range, $0.reason ?? "已删除") }
            combined.append(contentsOf: newSilenceCuts)
            let mergedCuts = TimelineSegmentBuilder.mergeCutIntervals(combined)
            let segments = TimelineSegmentBuilder.buildSegments(
                cuts: mergedCuts,
                baseKeepSegments: base.segments.filter { $0.status == .keep && $0.range.isOrdered },
                sourceDurationUs: sourceDurationUs,
                defaultLayout: defaultLayout
            )
            let keepRanges = segments.filter { $0.status == .keep }.map(\.range)
            let preservedZooms = base.zooms.filter { zoom in
                keepRanges.contains { $0.contains(zoom.range) }
            }
            return Timeline(
                schemaVersion: AppConstants.schemaVersion,
                segments: segments,
                zooms: preservedZooms
            )
        }

        let mergedCuts = TimelineSegmentBuilder.mergeCutIntervals(newSilenceCuts)
        let segments = TimelineSegmentBuilder.buildSegments(
            cuts: mergedCuts,
            baseKeepSegments: [],
            sourceDurationUs: sourceDurationUs,
            defaultLayout: defaultLayout
        )
        return Timeline(schemaVersion: AppConstants.schemaVersion, segments: segments, zooms: [])
    }
}
