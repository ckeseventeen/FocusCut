import Foundation

/// 长音频离线转写静音分片规划器。
///
/// macOS `SFSpeechURLRecognitionRequest` 处理超长音频（> 60s 或跨越长静音）时会重置内部缓冲，
/// 仅返回最后十余秒文本。本规划器沿静音中点把音频切为 ≤ 40s 的完整语段，既不切断字音又能避免丢段。
public enum SpeechChunkPlanner {

    public static func planChunks(
        durationUs: Int64,
        silences: [Silence],
        maxChunkUs: Int64 = 40_000_000,
        minSplitUs: Int64 = 12_000_000
    ) -> [TimeRange] {
        guard durationUs > 0 else { return [] }
        let limitUs = max(5_000_000, maxChunkUs)
        guard durationUs > limitUs else {
            return [TimeRange(startUs: 0, endUs: durationUs)]
        }

        let sortedSilences = silences
            .filter { $0.startUs < $0.endUs }
            .sorted { $0.startUs < $1.startUs }

        var chunks: [TimeRange] = []
        var cursorUs: Int64 = 0

        while cursorUs < durationUs {
            let hardEndUs = min(durationUs, cursorUs + limitUs)
            if hardEndUs >= durationUs {
                appendIfNonSilent(TimeRange(startUs: cursorUs, endUs: durationUs), silences: sortedSilences, into: &chunks)
                break
            }

            let searchFloor = cursorUs + min(minSplitUs, limitUs / 2)
            let splitCandidates = sortedSilences.filter { s in
                let mid = s.midpointUs
                return mid >= searchFloor && mid <= hardEndUs
            }

            let splitUs: Int64
            if let best = splitCandidates.max(by: { ($0.endUs - $0.startUs) < ($1.endUs - $1.startUs) }) {
                splitUs = best.midpointUs
            } else {
                splitUs = hardEndUs
            }

            let nextEnd = max(cursorUs + 1_000_000, min(durationUs, splitUs))
            appendIfNonSilent(TimeRange(startUs: cursorUs, endUs: nextEnd), silences: sortedSilences, into: &chunks)
            cursorUs = nextEnd
        }

        return chunks.isEmpty ? [TimeRange(startUs: 0, endUs: durationUs)] : chunks
    }

    private static func appendIfNonSilent(
        _ range: TimeRange,
        silences: [Silence],
        into chunks: inout [TimeRange]
    ) {
        guard range.isOrdered else { return }
        let coveredBySingleSilence = silences.contains { s in
            s.startUs <= range.startUs && s.endUs >= range.endUs
        }
        if !coveredBySingleSilence {
            chunks.append(range)
        }
    }
}
