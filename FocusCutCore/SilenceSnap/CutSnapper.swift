import Foundation

/// 刀位吸附失败的原因（绝不静默返回错误刀位）。
public enum SnapFailureReason: String, Codable, Equatable, Sendable, CustomStringConvertible {
    /// 音频中没有检测到任何可用静音段（例如高底噪或连续人声）。
    case noSilenceDetected = "音频未检测到可用静音段（可能底噪过高或无停顿）"
    /// 候选点两侧搜索半径内没有静音段。
    case noSilenceInWindow = "候选切点搜索半径内没有静音段"
    /// 候选点附近静音区间已被相邻保留词的 ASR 边界完全封锁。
    case blockedByProtectedWord = "可用静音边界被保留词占用，落刀会吃字"

    public var description: String { rawValue }
}

/// 刀位吸附结果（D7）。
public enum SnapOutcome: Equatable, Sendable {
    /// 成功吸附到静音段内部的安全切点。
    case snapped(cutUs: Int64, silence: Silence)
    /// 无法安全吸附，明确给出原因。
    case unsnappable(reason: SnapFailureReason)
}

/// 刀位吸附器（T-03 / D7）。
///
/// 词级时间戳只决定「删不删」，真正落刀点必须吸附到静音段中点，
/// 且以相邻保留词的 ASR 边界 `[word.startUs, word.endUs)` 为硬上限，绝不吃进保留词。
public enum CutSnapper {

    /// 把候选切点吸附到最近的可用静音段。
    ///
    /// - Parameters:
    ///   - candidateUs: 候选切点时间（源时间，微秒）。
    ///   - silences: 已提取的静音段列表。
    ///   - protectedWords: 相邻必须保留的词列表（切点不得落入其中任何一词内部）。
    ///   - searchRadiusUs: 搜索半径（默认 20ms，对应 T-03 完成标准 2）。
    public static func snap(
        candidateUs: Int64,
        silences: [Silence],
        protectedWords: [Word] = [],
        searchRadiusUs: Int64 = AppConstants.silenceSnapSearchRadiusUs
    ) -> SnapOutcome {
        guard !silences.isEmpty else {
            return .unsnappable(reason: .noSilenceDetected)
        }

        let windowStart = candidateUs - searchRadiusUs
        let windowEnd = candidateUs + searchRadiusUs

        let nearby = silences
            .filter { $0.endUs >= windowStart && $0.startUs <= windowEnd }
            .sorted { lhs, rhs in
                let d1 = distance(from: candidateUs, to: lhs)
                let d2 = distance(from: candidateUs, to: rhs)
                if d1 != d2 { return d1 < d2 }
                return abs(lhs.midpointUs - candidateUs) < abs(rhs.midpointUs - candidateUs)
            }

        guard !nearby.isEmpty else {
            return .unsnappable(reason: .noSilenceInWindow)
        }

        for silence in nearby {
            if let safeCut = safeCutPoint(inside: silence, protectedWords: protectedWords) {
                return .snapped(cutUs: safeCut, silence: silence)
            }
        }

        return .unsnappable(reason: .blockedByProtectedWord)
    }

    /// 计算给定点到静音段的最短距离（落在段内时为 0）。
    private static func distance(from pointUs: Int64, to silence: Silence) -> Int64 {
        if pointUs < silence.startUs { return silence.startUs - pointUs }
        if pointUs > silence.endUs { return pointUs - silence.endUs }
        return 0
    }

    /// 在保留词硬边界保护下计算静音段内的安全刀位。
    private static func safeCutPoint(inside silence: Silence, protectedWords: [Word]) -> Int64? {
        guard silence.startUs < silence.endUs else { return nil }

        // 将静音区间减去全部重叠保留词区间，收集所有互不重叠的安全子段。
        var safeIntervals: [TimeRange] = [TimeRange(startUs: silence.startUs, endUs: silence.endUs)]
        for word in protectedWords {
            guard word.endUs > silence.startUs, word.startUs < silence.endUs else { continue }
            var next: [TimeRange] = []
            for interval in safeIntervals {
                if word.endUs <= interval.startUs || word.startUs >= interval.endUs {
                    next.append(interval)
                } else {
                    if word.startUs > interval.startUs {
                        next.append(TimeRange(startUs: interval.startUs, endUs: word.startUs))
                    }
                    if word.endUs < interval.endUs {
                        next.append(TimeRange(startUs: word.endUs, endUs: interval.endUs))
                    }
                }
            }
            safeIntervals = next
            if safeIntervals.isEmpty { return nil }
        }

        let preferred = silence.midpointUs
        if safeIntervals.contains(where: { $0.contains(preferred) }) {
            return preferred
        }

        guard let chosen = safeIntervals.min(by: { lhs, rhs in
            let d1 = distanceToRange(from: preferred, to: lhs)
            let d2 = distanceToRange(from: preferred, to: rhs)
            if d1 != d2 { return d1 < d2 }
            return lhs.durationUs > rhs.durationUs
        }) else {
            return nil
        }

        return chosen.startUs + chosen.durationUs / 2
    }

    private static func distanceToRange(from pointUs: Int64, to range: TimeRange) -> Int64 {
        if pointUs < range.startUs { return range.startUs - pointUs }
        if pointUs >= range.endUs { return pointUs - range.endUs + 1 }
        return 0
    }
}
