import Foundation

/// 字幕确定性清洗与断句参数。
public struct SubtitleCleanupOptions: Codable, Equatable, Sendable {

    public var stripCertainFillers: Bool
    public var dedupeStutterRepeats: Bool
    public var maxCJKChars: Int
    public var maxLatinChars: Int
    public var pauseBreakUs: Int64
    public var maxCueDurationUs: Int64

    public init(
        stripCertainFillers: Bool = true,
        dedupeStutterRepeats: Bool = true,
        maxCJKChars: Int = AppConstants.subtitleMaxCJKCharsPerCue,
        maxLatinChars: Int = AppConstants.subtitleMaxLatinCharsPerCue,
        pauseBreakUs: Int64 = AppConstants.subtitlePauseBreakUs,
        maxCueDurationUs: Int64 = AppConstants.subtitleMaxCueDurationUs
    ) {
        self.stripCertainFillers = stripCertainFillers
        self.dedupeStutterRepeats = dedupeStutterRepeats
        self.maxCJKChars = maxCJKChars
        self.maxLatinChars = maxLatinChars
        self.pauseBreakUs = pauseBreakUs
        self.maxCueDurationUs = maxCueDurationUs
    }
}

/// 单条成片时间轴字幕（同时保留源时间以便与预览/烧录对齐）。
public struct SubtitleCue: Codable, Equatable, Sendable, Identifiable {

    public let id: String
    public let index: Int
    public var sourceStartUs: Int64
    public var sourceEndUs: Int64
    public var outputStartUs: Int64
    public var outputEndUs: Int64
    public let text: String
    public let wordIndices: [Int]
    public let averageConfidence: Double
    public var warnings: [String]

    public init(
        id: String,
        index: Int,
        sourceStartUs: Int64,
        sourceEndUs: Int64,
        outputStartUs: Int64,
        outputEndUs: Int64,
        text: String,
        wordIndices: [Int],
        averageConfidence: Double,
        warnings: [String] = []
    ) {
        self.id = id
        self.index = index
        self.sourceStartUs = sourceStartUs
        self.sourceEndUs = sourceEndUs
        self.outputStartUs = outputStartUs
        self.outputEndUs = outputEndUs
        self.text = text
        self.wordIndices = wordIndices
        self.averageConfidence = averageConfidence
        self.warnings = warnings
    }
}

/// 字幕生成与诊断摘要。
public struct SubtitleDiagnosticSummary: Codable, Equatable, Sendable {

    public let cueCount: Int
    public let strippedFillerCount: Int
    public let dedupedRepeatCount: Int
    public let longCueCount: Int
    public let lowConfidenceCueCount: Int

    public init(
        cueCount: Int,
        strippedFillerCount: Int,
        dedupedRepeatCount: Int,
        longCueCount: Int,
        lowConfidenceCueCount: Int
    ) {
        self.cueCount = cueCount
        self.strippedFillerCount = strippedFillerCount
        self.dedupedRepeatCount = dedupedRepeatCount
        self.longCueCount = longCueCount
        self.lowConfidenceCueCount = lowConfidenceCueCount
    }
}

/// 成片字幕生成器：严格按 `keep` 段映射源时间到成片时间，支持确定性清理与 SRT 导出。
public enum SubtitleGenerator {

    private static let sentenceEnders: Set<Character> = [
        "。", "！", "？", "!", "?", "；", ";"
    ]

    /// 将源媒体时间映射到成片输出时间（仅落在 `.keep` 段内时返回非 nil）。
    public static func mapSourceToOutputUs(_ sourceUs: Int64, timeline: Timeline) -> Int64? {
        var outputCursor: Int64 = 0
        for segment in timeline.segments where segment.status == .keep && segment.range.isOrdered {
            if segment.range.contains(sourceUs) {
                return outputCursor + (sourceUs - segment.sourceStartUs)
            }
            outputCursor += segment.range.durationUs
        }
        return nil
    }

    /// 由 `Transcript` 与 `Timeline` 生成不重叠、随剪辑同步的字幕列表。
    public static func generate(
        transcript: Transcript,
        timeline: Timeline,
        options: SubtitleCleanupOptions = .init()
    ) -> (cues: [SubtitleCue], diagnostics: SubtitleDiagnosticSummary) {
        let keepSegments = timeline.segments
            .filter { $0.status == .keep && $0.range.isOrdered }
            .sorted { $0.sourceStartUs < $1.sourceStartUs }
        let timelineEndUs = timeline.segments.map(\.sourceEndUs).max() ?? 0

        struct MappedWord {
            let wordIndex: Int
            let word: Word
            let clampedSourceStartUs: Int64
            let clampedSourceEndUs: Int64
            let outputStartUs: Int64
            let outputEndUs: Int64
        }

        let indexedWords = transcript.words.enumerated()
            .map { entry -> (wordIndex: Int, word: Word, wordStart: Int64, midpoint: Int64) in
                let wordStart = max(0, entry.element.startUs)
                let wordEnd = max(wordStart, entry.element.endUs)
                let rawMid = wordStart + (wordEnd - wordStart) / 2
                let midpoint = timelineEndUs > 0 ? min(timelineEndUs - 1, rawMid) : rawMid
                return (wordIndex: entry.offset, word: entry.element, wordStart: wordStart, midpoint: midpoint)
            }
            .sorted { lhs, rhs in
                if lhs.midpoint != rhs.midpoint { return lhs.midpoint < rhs.midpoint }
                if lhs.wordStart != rhs.wordStart { return lhs.wordStart < rhs.wordStart }
                return lhs.wordIndex < rhs.wordIndex
            }

        var cues: [SubtitleCue] = []
        var strippedFillerCount = 0
        var dedupedRepeatCount = 0
        var longCueCount = 0
        var lowConfidenceCueCount = 0
        var outputCursor: Int64 = 0

        func flush(_ bucket: [MappedWord]) {
            guard let first = bucket.first, let last = bucket.last else { return }
            let joined = joinWords(bucket.map(\.word.text))
            guard !joined.isEmpty else { return }

            let avgConf = bucket.reduce(0.0) { $0 + $1.word.confidence } / Double(bucket.count)
            let charLimit = containsCJK(joined) ? options.maxCJKChars : options.maxLatinChars
            var warnings: [String] = []
            if joined.count > charLimit {
                warnings.append("too_long")
                longCueCount += 1
            }
            if avgConf < 0.65 {
                warnings.append("low_confidence")
                lowConfidenceCueCount += 1
            }

            let cueSourceStart = bucket.map(\.clampedSourceStartUs).min() ?? first.clampedSourceStartUs
            let cueSourceEnd = max(cueSourceStart + 1, bucket.map(\.clampedSourceEndUs).max() ?? last.clampedSourceEndUs)
            let cueOutputStart = bucket.map(\.outputStartUs).min() ?? first.outputStartUs
            let cueOutputEnd = max(cueOutputStart + 1, bucket.map(\.outputEndUs).max() ?? last.outputEndUs)

            let index = cues.count + 1
            cues.append(SubtitleCue(
                id: String(format: "cue_%04d", index),
                index: index,
                sourceStartUs: cueSourceStart,
                sourceEndUs: cueSourceEnd,
                outputStartUs: cueOutputStart,
                outputEndUs: cueOutputEnd,
                text: joined,
                wordIndices: bucket.map(\.wordIndex),
                averageConfidence: avgConf,
                warnings: warnings
            ))
        }

        var wordCursor = 0
        for segment in keepSegments {
            while wordCursor < indexedWords.count && indexedWords[wordCursor].midpoint < segment.sourceStartUs {
                wordCursor += 1
            }

            var bucket: [MappedWord] = []
            var previousKeptWord: Word?

            while wordCursor < indexedWords.count && indexedWords[wordCursor].midpoint < segment.sourceEndUs {
                let entry = indexedWords[wordCursor]
                wordCursor += 1
                let wordIndex = entry.wordIndex
                let word = entry.word

                if options.stripCertainFillers && FillerWordDetector.isCertainFiller(word.text) {
                    strippedFillerCount += 1
                    continue
                }
                if options.dedupeStutterRepeats,
                   let prev = previousKeptWord,
                   FillerWordDetector.isStutterRepeat(previous: prev, current: word) {
                    dedupedRepeatCount += 1
                    continue
                }

                let clampedStart = max(segment.sourceStartUs, min(segment.sourceEndUs - 1, word.startUs))
                let clampedEnd = max(clampedStart + 1, min(segment.sourceEndUs, word.endUs))
                let outStart = outputCursor + (clampedStart - segment.sourceStartUs)
                let outEnd = outputCursor + (clampedEnd - segment.sourceStartUs)
                let mapped = MappedWord(
                    wordIndex: wordIndex,
                    word: word,
                    clampedSourceStartUs: clampedStart,
                    clampedSourceEndUs: clampedEnd,
                    outputStartUs: outStart,
                    outputEndUs: outEnd
                )

                if let last = bucket.last {
                    let gap = mapped.outputStartUs - last.outputEndUs
                    let candidateText = joinWords(bucket.map(\.word.text) + [word.text])
                    let limit = containsCJK(candidateText) ? options.maxCJKChars : options.maxLatinChars
                    let duration = mapped.outputEndUs - bucket[0].outputStartUs

                    let shouldBreak = gap >= options.pauseBreakUs
                        || candidateText.count > limit
                        || duration > options.maxCueDurationUs
                    if shouldBreak {
                        flush(bucket)
                        bucket.removeAll(keepingCapacity: true)
                    }
                }

                bucket.append(mapped)
                previousKeptWord = word

                let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let lastChar = trimmed.last, sentenceEnders.contains(lastChar) {
                    flush(bucket)
                    bucket.removeAll(keepingCapacity: true)
                }
            }

            flush(bucket)
            outputCursor += segment.range.durationUs
        }

        // 确保相邻字幕的源时间与输出时间均单调且不重叠（整数微秒计算）。
        for idx in 1..<max(cues.count, 1) where cues.count > 1 {
            if cues[idx].sourceStartUs < cues[idx - 1].sourceStartUs {
                cues[idx].sourceStartUs = cues[idx - 1].sourceStartUs
                cues[idx].sourceEndUs = max(cues[idx].sourceStartUs + 1, cues[idx].sourceEndUs)
            }
            if cues[idx].sourceStartUs < cues[idx - 1].sourceEndUs {
                cues[idx - 1].sourceEndUs = max(cues[idx - 1].sourceStartUs + 1, cues[idx].sourceStartUs)
            }
            if cues[idx].outputStartUs < cues[idx - 1].outputStartUs {
                cues[idx].outputStartUs = cues[idx - 1].outputStartUs
                cues[idx].outputEndUs = max(cues[idx].outputStartUs + 1, cues[idx].outputEndUs)
            }
            if cues[idx].outputStartUs < cues[idx - 1].outputEndUs {
                cues[idx - 1].outputEndUs = max(cues[idx - 1].outputStartUs + 1, cues[idx].outputStartUs)
                if !cues[idx - 1].warnings.contains("overlap_adjusted") {
                    cues[idx - 1].warnings.append("overlap_adjusted")
                }
            }
        }

        let diagnostics = SubtitleDiagnosticSummary(
            cueCount: cues.count,
            strippedFillerCount: strippedFillerCount,
            dedupedRepeatCount: dedupedRepeatCount,
            longCueCount: longCueCount,
            lowConfidenceCueCount: lowConfidenceCueCount
        )
        return (cues, diagnostics)
    }

    /// 导出标准 `.srt` 文本（纯整数微秒换算 `HH:MM:SS,mmm`，无浮点误差）。
    public static func formatSRT(_ cues: [SubtitleCue]) -> String {
        guard !cues.isEmpty else { return "" }
        return cues.enumerated().map { offset, cue in
            let start = formatSRTTimestamp(us: cue.outputStartUs)
            let end = formatSRTTimestamp(us: max(cue.outputStartUs + 1_000, cue.outputEndUs))
            return "\(offset + 1)\n\(start) --> \(end)\n\(cue.text)\n"
        }.joined(separator: "\n")
    }

    /// 检索给定源时间命中的字幕（二分查找，供预览与 MP4/GIF 烧录复用）。
    public static func activeCue(atSourceUs sourceUs: Int64, cues: [SubtitleCue]) -> SubtitleCue? {
        guard !cues.isEmpty else { return nil }
        var low = 0
        var high = cues.count - 1
        var candidate = -1
        while low <= high {
            let mid = low + (high - low) / 2
            if cues[mid].sourceStartUs <= sourceUs {
                candidate = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        guard candidate >= 0 else { return nil }
        let anchorStartUs = cues[candidate].sourceStartUs
        var idx = candidate
        while idx >= 0 && cues[idx].sourceStartUs == anchorStartUs {
            let cue = cues[idx]
            if sourceUs >= cue.sourceStartUs && sourceUs < cue.sourceEndUs {
                return cue
            }
            idx -= 1
        }
        return nil
    }

    /// 格式化 `HH:MM:SS,mmm`。
    public static func formatSRTTimestamp(us: Int64) -> String {
        let totalMs = max(0, us) / 1_000
        let ms = totalMs % 1_000
        let totalSec = totalMs / 1_000
        let sec = totalSec % 60
        let totalMin = totalSec / 60
        let min = totalMin % 60
        let hours = totalMin / 60
        return String(format: "%02lld:%02lld:%02lld,%03lld", hours, min, sec, ms)
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0x3040...0x30FF).contains(scalar.value)
        }
    }

    private static func joinWords(_ tokens: [String]) -> String {
        var result = ""
        for raw in tokens {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            if result.isEmpty {
                result = token
                continue
            }
            let prevIsCJK = result.unicodeScalars.last.map { (0x4E00...0x9FFF).contains($0.value) } ?? false
            let currIsCJK = token.unicodeScalars.first.map { (0x4E00...0x9FFF).contains($0.value) } ?? false
            let currIsPunct = token.first.map { "。，！？；：,.!?;:".contains($0) } ?? false
            if prevIsCJK || currIsCJK || currIsPunct {
                result += token
            } else {
                result += " " + token
            }
        }
        return result
    }
}
