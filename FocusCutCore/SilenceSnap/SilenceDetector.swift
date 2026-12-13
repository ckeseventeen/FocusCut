import Foundation

/// 基于 RMS 能量包络的静音段提取器（T-03 / D7）。
public enum SilenceDetector {

    /// 从音频文件中提取连续静音段。
    ///
    /// - Parameters:
    ///   - wave: 麦克风波形。
    ///   - thresholdDbfs: 判定静音的电平上限（dBFS）。
    ///   - minDurationUs: 最小静音时长（微秒，默认 140ms）。
    /// - Returns: 按时间升序排列、互不重叠的静音段；高底噪且无明显静音时返回空数组。
    public static func detect(
        in wave: PCMWaveFile,
        thresholdDbfs: Double = AppConstants.silenceThresholdDbfs,
        minDurationUs: Int64 = AppConstants.silenceMinDurationUs
    ) -> [Silence] {
        let envelope = RMSEnvelope.compute(wave: wave)
        guard !envelope.isEmpty else { return [] }

        // 高底噪防误报：当整段音频非纯数字静音且电平起伏 < 10dB 时，视为平坦底噪/无明显静音。
        let sortedDb = envelope.map(\.dbfs).sorted()
        if let minDb = sortedDb.first {
            let p95 = sortedDb[max(0, Int(Double(sortedDb.count - 1) * 0.95))]
            if (p95 - minDb) < AppConstants.silenceMinDynamicRangeDb
                && minDb > RMSEnvelope.silenceFloorDbfs + 1.0 {
                return []
            }
        }

        var rawRanges: [TimeRange] = []
        var activeStartUs: Int64?

        for (index, frame) in envelope.enumerated() {
            let isQuiet = frame.dbfs <= thresholdDbfs
            if isQuiet {
                if activeStartUs == nil {
                    activeStartUs = index == 0 ? frame.startUs : frame.centerUs
                }
            } else if let start = activeStartUs {
                let end = frame.centerUs
                if end > start {
                    rawRanges.append(TimeRange(startUs: start, endUs: end))
                }
                activeStartUs = nil
            }
        }
        if let start = activeStartUs, let last = envelope.last {
            let end = last.endUs
            if end > start {
                rawRanges.append(TimeRange(startUs: start, endUs: end))
            }
        }

        let merged = mergeGlitches(rawRanges, maxGapUs: AppConstants.silenceGlitchMergeUs)
        let refinedRanges = merged.map { refineBoundaries($0, wave: wave, thresholdDbfs: thresholdDbfs) }
            .filter(\.isOrdered)
            .sorted { $0.startUs < $1.startUs }
        let nonOverlapping = mergeGlitches(refinedRanges, maxGapUs: 0)
        return nonOverlapping.compactMap { precise -> Silence? in
            guard precise.durationUs >= minDurationUs else { return nil }
            return Silence(startUs: precise.startUs, endUs: precise.endUs)
        }
    }

    /// 合并相邻极短间隔的静音碎片（去除瞬态毛刺）。
    private static func mergeGlitches(_ ranges: [TimeRange], maxGapUs: Int64) -> [TimeRange] {
        guard let first = ranges.first else { return [] }
        var result: [TimeRange] = [first]
        for current in ranges.dropFirst() {
            let lastIndex = result.count - 1
            if current.startUs - result[lastIndex].endUs <= maxGapUs {
                result[lastIndex] = TimeRange(startUs: result[lastIndex].startUs, endUs: current.endUs)
            } else {
                result.append(current)
            }
        }
        return result
    }

    /// 在粗边界附近用 1ms 细窗口定位精确进出静音时刻，将误差压到 ≤ 2ms。
    private static func refineBoundaries(
        _ range: TimeRange,
        wave: PCMWaveFile,
        thresholdDbfs: Double
    ) -> TimeRange {
        let fineWindowUs: Int64 = 2_000
        let stepUs: Int64 = 1_000
        let searchSpanUs: Int64 = AppConstants.silenceFrameWindowUs
        let fullScale = Double(wave.fullScale)
        let fineFrames = max(1, wave.frameIndex(forUs: fineWindowUs))

        func isQuiet(atUs us: Int64) -> Bool {
            let frame = wave.frameIndex(forUs: us)
            guard frame >= 0, frame < wave.frameCount else { return false }
            let db = RMSEnvelope.frameDbfs(
                wave: wave,
                frameRange: frame..<(frame + fineFrames),
                fullScale: fullScale
            )
            return db <= thresholdDbfs
        }

        var refinedStart = range.startUs
        if range.startUs > 0 {
            let low = max(0, range.startUs - searchSpanUs)
            let high = min(max(0, wave.durationUs - fineWindowUs), range.startUs + searchSpanUs)
            var cursor = low
            while cursor <= high {
                if isQuiet(atUs: cursor) {
                    refinedStart = cursor
                    break
                }
                cursor += stepUs
            }
        }

        var refinedEnd = range.endUs
        if range.endUs < wave.durationUs {
            let low = max(refinedStart, range.endUs - searchSpanUs)
            let maxStart = max(0, wave.durationUs - fineWindowUs)
            let high = min(maxStart, range.endUs + searchSpanUs)
            var cursor = high
            while cursor >= low {
                if isQuiet(atUs: cursor) {
                    refinedEnd = min(wave.durationUs, cursor + fineWindowUs)
                    break
                }
                cursor -= stepUs
            }
        }

        return TimeRange(startUs: refinedStart, endUs: max(refinedStart, refinedEnd))
    }
}
