import Foundation

/// `whisper-cli -ojf` 导出的单条原始 Token（保留前导空白用于识别英文子词边界）。
public struct WhisperRawToken: Sendable, Equatable {
    public let text: String
    public let fromMs: Int64
    public let toMs: Int64

    public init(text: String, fromMs: Int64, toMs: Int64) {
        self.text = text
        self.fromMs = fromMs
        self.toMs = toMs
    }
}

/// 将 Whisper BPE 子词与独立标点合并为规范词序列：
/// - 独立尾随标点（`,` / `。` / `，` 等）吸附到前一词末尾，避免污染章节标题与字词索引；
/// - 无前导空白的 ASCII/数字子词（如 `A`+`2`、`D`+`oc`、`G`+`imini`）合并为整词。
public enum WhisperTokenMerger {

    private static let trailingPunctuation: Set<Character> = [
        ",", ".", "!", "?", ";", ":",
        "，", "。", "！", "？", "；", "：", "、", "…",
        "”", "’", ")", "）", "》", "】"
    ]

    public static func mergeTokens(
        _ tokens: [WhisperRawToken],
        startOffsetUs: Int64,
        maxDurationUs: Int64,
        confidence: Double = 0.90
    ) -> [Word] {
        guard maxDurationUs > 0 else { return [] }
        var words: [Word] = []

        for tok in tokens {
            let trimmed = tok.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("["),
                  !trimmed.hasPrefix("<|") else {
                continue
            }

            let rawStart = tok.fromMs * 1_000 + startOffsetUs
            let rawEnd = max(rawStart + 10_000, tok.toMs * 1_000 + startOffsetUs)
            guard rawStart < maxDurationUs else { continue }
            let clampedStart = max(0, rawStart)
            let clampedEnd = min(maxDurationUs, rawEnd)
            guard clampedStart < clampedEnd else { continue }

            // 1. 独立尾随标点吸附到前一词末尾；若为句首孤立标点则跳过。
            if trimmed.allSatisfy({ trailingPunctuation.contains($0) }) {
                if let last = words.popLast() {
                    let merged = Word(
                        text: last.text + trimmed,
                        startUs: last.startUs,
                        endUs: min(maxDurationUs, max(last.endUs, clampedEnd)),
                        confidence: last.confidence
                    )
                    words.append(merged)
                }
                continue
            }

            // 2. 无前导空白且紧邻（≤40ms）的 ASCII/数字子词与前一 ASCII 词合并（避免 `A 2`、`D oc` 断词）。
            let hasLeadingSpace = tok.text.first?.isWhitespace ?? false
            if !hasLeadingSpace,
               let last = words.last,
               clampedStart - last.endUs <= 40_000,
               shouldMergeASCIIContinuation(previous: last.text, current: trimmed) {
                words.removeLast()
                let merged = Word(
                    text: last.text + trimmed,
                    startUs: last.startUs,
                    endUs: min(maxDurationUs, max(last.endUs, clampedEnd)),
                    confidence: min(last.confidence, confidence)
                )
                words.append(merged)
                continue
            }

            words.append(Word(
                text: trimmed,
                startUs: clampedStart,
                endUs: clampedEnd,
                confidence: confidence
            ))
        }

        return words
    }

    private static func shouldMergeASCIIContinuation(previous: String, current: String) -> Bool {
        guard let prevLast = previous.unicodeScalars.last,
              let currFirst = current.unicodeScalars.first else {
            return false
        }
        return isASCIIWordScalar(prevLast) && isASCIIContinuationScalar(currFirst)
    }

    private static func isASCIIWordScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x30...0x39).contains(v)
            || (0x41...0x5A).contains(v)
            || (0x61...0x7A).contains(v)
            || v == 0x2D // '-'
            || v == 0x27 // '\''
    }

    private static func isASCIIContinuationScalar(_ scalar: UnicodeScalar) -> Bool {
        isASCIIWordScalar(scalar)
    }
}
