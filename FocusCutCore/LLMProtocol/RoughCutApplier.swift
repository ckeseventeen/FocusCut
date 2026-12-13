import Foundation

/// 把 `RoughCutSuggestion` 落地为通过校验的 `Timeline` 与修正后的 `Transcript`（D7 + D8）。
public enum RoughCutApplier {

    /// 应用大模型粗剪建议：
    /// 1. 应用拼写修正到副本 `Transcript`；
    /// 2. 对每条 `cutWordRange`，利用 `CutSnapper` 将左右刀位吸附到静音段中点并保护相邻保留词；
    /// 3. 生成连续无空洞的 `segments`，迁移仍然完全落在 `keep` 段内的 `zooms`；
    /// 4. 强制过 `EDLValidator`，不通过则抛出 `LLMError.edlValidationFailed`。
    public static func apply(
        _ suggestion: RoughCutSuggestion,
        to transcript: Transcript,
        baseTimeline: Timeline,
        sourceDurationUs: Int64,
        defaultLayout: Layout = .macWithPip
    ) throws -> (timeline: Timeline, transcript: Transcript) {
        guard sourceDurationUs > 0 else {
            return (baseTimeline, transcript)
        }

        var updatedTranscript = transcript
        var cutWordIndices = Set<Int>()
        for action in suggestion.actions {
            if case .cutWordRange(let startIndex, let endIndex, _) = action,
               startIndex <= endIndex,
               updatedTranscript.words.indices.contains(startIndex),
               updatedTranscript.words.indices.contains(endIndex) {
                for idx in startIndex...endIndex {
                    cutWordIndices.insert(idx)
                }
            }
        }
        let allProtectedWords = updatedTranscript.words.enumerated()
            .filter { !cutWordIndices.contains($0.offset) }
            .map(\.element)

        var cutIntervals: [(range: TimeRange, reason: String)] = []

        for action in suggestion.actions {
            switch action {
            case .replaceText(let wordIndex, let corrected):
                guard updatedTranscript.words.indices.contains(wordIndex), !corrected.isEmpty else { continue }
                updatedTranscript.words[wordIndex].text = corrected

            case .cutWordRange(let startIndex, let endIndex, let reason):
                guard startIndex <= endIndex,
                      updatedTranscript.words.indices.contains(startIndex),
                      updatedTranscript.words.indices.contains(endIndex) else { continue }

                let firstWord = updatedTranscript.words[startIndex]
                let lastWord = updatedTranscript.words[endIndex]
                let firstStart = max(0, min(sourceDurationUs, firstWord.startUs))
                let lastEnd = max(firstStart, min(sourceDurationUs, lastWord.endUs))

                let leftBoundary = snapBoundary(
                    candidateUs: firstStart,
                    fallbackUs: max(0, firstStart - AppConstants.breathDefaultUs / 2),
                    side: .left,
                    silences: updatedTranscript.silences,
                    protectedWords: allProtectedWords,
                    clampRange: 0...firstStart
                )
                let rightBoundary = snapBoundary(
                    candidateUs: lastEnd,
                    fallbackUs: min(sourceDurationUs, lastEnd + AppConstants.breathDefaultUs / 2),
                    side: .right,
                    silences: updatedTranscript.silences,
                    protectedWords: allProtectedWords,
                    clampRange: lastEnd...sourceDurationUs
                )

                if leftBoundary < rightBoundary {
                    cutIntervals.append((TimeRange(startUs: leftBoundary, endUs: rightBoundary), reason))
                }
            }
        }

        // 同时保留原有 Timeline 中已手动标记为 cut 的区间。
        for seg in baseTimeline.segments where seg.status == .cut && seg.range.isOrdered {
            cutIntervals.append((seg.range, seg.reason ?? "已删除"))
        }

        let clampedCuts: [(range: TimeRange, reason: String)] = cutIntervals.compactMap { item in
            let s = max(0, min(sourceDurationUs, item.range.startUs))
            let e = max(0, min(sourceDurationUs, item.range.endUs))
            guard s < e else { return nil }
            return (TimeRange(startUs: s, endUs: e), item.reason)
        }
        let mergedCuts = mergeIntervals(clampedCuts)
        let segments = buildSegments(
            cuts: mergedCuts,
            baseKeepSegments: baseTimeline.segments.filter { $0.status == .keep && $0.range.isOrdered },
            sourceDurationUs: sourceDurationUs,
            defaultLayout: defaultLayout
        )

        let keepRanges = segments.filter { $0.status == .keep }.map(\.range)
        let preservedZooms = baseTimeline.zooms.filter { zoom in
            keepRanges.contains { $0.contains(zoom.range) }
        }

        let candidateTimeline = Timeline(
            schemaVersion: AppConstants.schemaVersion,
            segments: segments,
            zooms: preservedZooms
        )

        let validation = EDLValidator.validate(timeline: candidateTimeline, sourceDurationUs: sourceDurationUs)
        guard validation.isValid else {
            throw LLMError.edlValidationFailed(validation.errors)
        }

        return (candidateTimeline, updatedTranscript)
    }

    private enum BoundarySide {
        case left
        case right
    }

    private static func snapBoundary(
        candidateUs: Int64,
        fallbackUs: Int64,
        side: BoundarySide,
        silences: [Silence],
        protectedWords: [Word],
        clampRange: ClosedRange<Int64>
    ) -> Int64 {
        let effectiveRange: ClosedRange<Int64>
        switch side {
        case .left:
            let hardFloor = protectedWords
                .filter { $0.startUs < clampRange.upperBound }
                .map { min(clampRange.upperBound, $0.endUs) }
                .max() ?? clampRange.lowerBound
            let lower = min(clampRange.upperBound, max(clampRange.lowerBound, hardFloor))
            effectiveRange = lower...clampRange.upperBound
        case .right:
            let hardCeiling = protectedWords
                .filter { $0.endUs > clampRange.lowerBound }
                .map { max(clampRange.lowerBound, $0.startUs) }
                .min() ?? clampRange.upperBound
            let upper = max(clampRange.lowerBound, min(clampRange.upperBound, hardCeiling))
            effectiveRange = clampRange.lowerBound...upper
        }

        let searchWindow = max(AppConstants.silenceSnapSearchRadiusUs, AppConstants.breathMaxUs * 2)
        if case .snapped(let cutUs, _) = CutSnapper.snap(
            candidateUs: candidateUs,
            silences: silences,
            protectedWords: protectedWords,
            searchRadiusUs: searchWindow
        ), effectiveRange.contains(cutUs) {
            return cutUs
        }

        // 若无足够接近的静音段，采用严格不超过保留词硬边界的气口安全位置（D7）。
        return min(max(fallbackUs, effectiveRange.lowerBound), effectiveRange.upperBound)
    }

    private static func mergeIntervals(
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

    private static func buildSegments(
        cuts: [(range: TimeRange, reason: String)],
        baseKeepSegments: [Segment],
        sourceDurationUs: Int64,
        defaultLayout: Layout
    ) -> [Segment] {
        var segments: [Segment] = []
        var cursor: Int64 = 0
        var seq = 1
        let sortedBaseKeeps = baseKeepSegments.sorted { $0.sourceStartUs < $1.sourceStartUs }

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
}
