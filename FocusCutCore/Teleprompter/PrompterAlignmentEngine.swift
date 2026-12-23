import Foundation

/// 提词器语音跟随状态机状态（遵循 AGENTS.md：状态用枚举表示，不堆叠布尔开关）。
public enum PrompterTrackerState: Equatable, Sendable {
    /// 正常跟随脚本进度。
    case tracking(sentenceIndex: Int)
    /// 检测到自由发挥/偏离原稿，暂停滚屏等待说回原稿。
    case holdingOffScript(sentenceIndex: Int, sinceUs: Int64)
    /// 用户手动暂停。
    case manualPaused(sentenceIndex: Int)

    public var currentSentenceIndex: Int {
        switch self {
        case .tracking(let idx), .holdingOffScript(let idx, _), .manualPaused(let idx):
            return idx
        }
    }

    public var isHoldingOffScript: Bool {
        if case .holdingOffScript = self { return true }
        return false
    }
}

/// 语音跟随状态机对一次识别输入的更新结果。
public struct PrompterAlignmentUpdate: Equatable, Sendable {
    public var state: PrompterTrackerState
    public var didAdvance: Bool
    public var didReenterFromOffScript: Bool
    public var matchedAnchor: String?

    public init(
        state: PrompterTrackerState,
        didAdvance: Bool = false,
        didReenterFromOffScript: Bool = false,
        matchedAnchor: String? = nil
    ) {
        self.state = state
        self.didAdvance = didAdvance
        self.didReenterFromOffScript = didReenterFromOffScript
        self.matchedAnchor = matchedAnchor
    }
}

/// 离线语音驱动的提词器对齐与自由发挥悬停回接引擎（纯 Swift，无系统框架依赖）。
public struct PrompterAlignmentEngine: Sendable {

    public let document: ScriptDocument
    public private(set) var state: PrompterTrackerState
    public private(set) var lastMatchTimeUs: Int64
    public private(set) var telemetry: PrompterTelemetry

    private var recordedChapters: Set<String> = []
    private var consumedTranscriptLength: Int = 0
    private var lastCumulativeLength: Int = 0
    private var bestCurrentSentenceScore: Double = 0

    public init(document: ScriptDocument, startTimeUs: Int64 = 0) {
        self.document = document
        self.state = .tracking(sentenceIndex: 0)
        self.lastMatchTimeUs = startTimeUs
        self.telemetry = PrompterTelemetry()
        if let firstChapter = document.sentences.first?.chapterTitle {
            recordedChapters.insert(firstChapter)
            telemetry.chapterMarkers.append(PrompterChapterMarker(title: firstChapter, timeUs: startTimeUs))
        }
    }

    /// 重置实时语音流游标（语音识别会话自动续接重启或录制恢复时调用）。
    public mutating func resetSpeechStream() {
        consumedTranscriptLength = 0
        lastCumulativeLength = 0
        bestCurrentSentenceScore = 0
    }

    /// 手动跳转到指定句子（全局快捷键或滚轮微调介入）。
    @discardableResult
    public mutating func jump(to index: Int, atUs timeUs: Int64) -> PrompterTrackerState {
        guard !document.sentences.isEmpty else { return state }
        let clamped = max(0, min(document.sentences.count - 1, index))
        closeOffScriptIfNeeded(endUs: timeUs)
        lastMatchTimeUs = timeUs
        bestCurrentSentenceScore = 0
        state = .tracking(sentenceIndex: clamped)
        recordChapterIfNew(for: clamped, atUs: timeUs)
        return state
    }

    /// 切换手动暂停/恢复。
    @discardableResult
    public mutating func setManualPaused(_ paused: Bool, atUs timeUs: Int64) -> PrompterTrackerState {
        let idx = state.currentSentenceIndex
        bestCurrentSentenceScore = 0
        if paused {
            closeOffScriptIfNeeded(endUs: timeUs)
            state = .manualPaused(sentenceIndex: idx)
        } else {
            lastMatchTimeUs = timeUs
            state = .tracking(sentenceIndex: idx)
        }
        return state
    }

    /// 录制结束时闭合尚未结束的自由发挥区间并返回完整遥测数据。
    public mutating func finish(atUs endUs: Int64) -> PrompterTelemetry {
        closeOffScriptIfNeeded(endUs: endUs)
        return telemetry
    }

    /// 处理 `SFSpeechAudioBufferRecognitionRequest` 产出的累计转写全文：
    /// 只匹配尚未消费的新增文本滑窗，避免旧句锚点反复命中导致永远不进入「自由发挥悬停」。
    public mutating func processCumulativeTranscript(_ fullText: String, atUs timeUs: Int64) -> PrompterAlignmentUpdate {
        guard !document.sentences.isEmpty else {
            return PrompterAlignmentUpdate(state: state)
        }
        if case .manualPaused = state {
            return PrompterAlignmentUpdate(state: state)
        }

        if fullText.count < lastCumulativeLength {
            consumedTranscriptLength = 0
            bestCurrentSentenceScore = 0
        }
        if fullText.count == lastCumulativeLength {
            return PrompterAlignmentUpdate(state: state)
        }
        lastCumulativeLength = fullText.count

        let dropCount = min(consumedTranscriptLength, fullText.count)
        let unconsumed = String(fullText.dropFirst(dropCount))
        let window = String(unconsumed.suffix(48))
        guard !window.isEmpty else {
            return PrompterAlignmentUpdate(state: state)
        }

        let currentIdx = state.currentSentenceIndex
        if let best = findBestMatch(in: window, from: currentIdx) {
            let wasHolding = state.isHoldingOffScript
            let shouldAdvanceCurrent = best.index == currentIdx && best.score >= 0.72 && currentIdx + 1 < document.sentences.count
            if best.index > currentIdx || shouldAdvanceCurrent || wasHolding {
                consumedTranscriptLength = fullText.count
                bestCurrentSentenceScore = 0
                return applyMatch(best, currentIdx: currentIdx, atUs: timeUs)
            }

            // 仍停留在当前句且未达到推进阈值：仅在匹配分明显提升时视为新锚点进展。
            if best.score > bestCurrentSentenceScore + 0.02 {
                bestCurrentSentenceScore = best.score
                lastMatchTimeUs = timeUs
                telemetry.anchorHits.append(
                    PrompterAnchorHit(sentenceIndex: best.index, matchedAnchor: best.anchor, timeUs: timeUs)
                )
                return PrompterAlignmentUpdate(
                    state: state,
                    didAdvance: false,
                    didReenterFromOffScript: false,
                    matchedAnchor: best.anchor
                )
            }
        }

        return evaluateHoldTransition(currentIdx: currentIdx, atUs: timeUs)
    }

    /// 处理一段最新识别到的语音文本（部分结果或最终结果）。
    public mutating func processSpokenSegment(_ spokenText: String, atUs timeUs: Int64) -> PrompterAlignmentUpdate {
        guard !document.sentences.isEmpty else {
            return PrompterAlignmentUpdate(state: state)
        }
        if case .manualPaused = state {
            return PrompterAlignmentUpdate(state: state)
        }

        let currentIdx = state.currentSentenceIndex
        if let best = findBestMatch(in: spokenText, from: currentIdx) {
            return applyMatch(best, currentIdx: currentIdx, atUs: timeUs)
        }

        return evaluateHoldTransition(currentIdx: currentIdx, atUs: timeUs)
    }

    private func findBestMatch(
        in spokenText: String,
        from currentIdx: Int
    ) -> (index: Int, score: Double, anchor: String)? {
        let windowEnd = min(
            document.sentences.count - 1,
            currentIdx + AppConstants.prompterReentryWindowSentences
        )
        let normalizedSpoken = spokenText.lowercased()
        let spokenTokens = Self.tokenize(spokenText)

        var bestMatch: (index: Int, score: Double, anchor: String)?
        for candidateIdx in currentIdx...windowEnd {
            let sentence = document.sentences[candidateIdx]
            let match = Self.matchScore(
                sentence: sentence,
                normalizedSpoken: normalizedSpoken,
                spokenTokens: spokenTokens
            )
            // 回接或跳句比当前句要求略高阈值，避免噪声误跳。
            let threshold = candidateIdx == currentIdx
                ? AppConstants.prompterMinAnchorMatchRatio
                : max(AppConstants.prompterMinAnchorMatchRatio, 0.5)
            guard match.ratio >= threshold, let anchor = match.bestAnchor else { continue }
            if let existing = bestMatch {
                if candidateIdx > existing.index || match.ratio > existing.score {
                    bestMatch = (candidateIdx, match.ratio, anchor)
                }
            } else {
                bestMatch = (candidateIdx, match.ratio, anchor)
            }
        }
        return bestMatch
    }

    private mutating func applyMatch(
        _ best: (index: Int, score: Double, anchor: String),
        currentIdx: Int,
        atUs timeUs: Int64
    ) -> PrompterAlignmentUpdate {
        let wasHolding = state.isHoldingOffScript
        if wasHolding {
            closeOffScriptIfNeeded(endUs: timeUs)
        }
        lastMatchTimeUs = timeUs
        // 当前句高比例命中时，若尚未到末尾则平滑推进到下一句；若命中后续句则直接回接跳至该句。
        let nextIdx: Int
        if best.index == currentIdx && best.score >= 0.72 && currentIdx + 1 < document.sentences.count {
            nextIdx = currentIdx + 1
            bestCurrentSentenceScore = 0
        } else if best.index != currentIdx {
            nextIdx = best.index
            bestCurrentSentenceScore = 0
        } else {
            nextIdx = best.index
        }

        state = .tracking(sentenceIndex: nextIdx)
        telemetry.anchorHits.append(
            PrompterAnchorHit(sentenceIndex: best.index, matchedAnchor: best.anchor, timeUs: timeUs)
        )
        recordChapterIfNew(for: nextIdx, atUs: timeUs)
        return PrompterAlignmentUpdate(
            state: state,
            didAdvance: nextIdx != currentIdx,
            didReenterFromOffScript: wasHolding,
            matchedAnchor: best.anchor
        )
    }

    private mutating func evaluateHoldTransition(currentIdx: Int, atUs timeUs: Int64) -> PrompterAlignmentUpdate {
        // 未命中任何窗口锚点：若持续超过阈值则进入「自由发挥悬停」状态，不盲目滚屏。
        if case .tracking(let idx) = state,
           timeUs - lastMatchTimeUs >= AppConstants.prompterHoldThresholdUs {
            state = .holdingOffScript(sentenceIndex: idx, sinceUs: lastMatchTimeUs)
        }
        return PrompterAlignmentUpdate(state: state)
    }

    private mutating func closeOffScriptIfNeeded(endUs: Int64) {
        if case .holdingOffScript(_, let sinceUs) = state, endUs > sinceUs {
            telemetry.offScriptIntervals.append(OffScriptInterval(startUs: sinceUs, endUs: endUs))
        }
    }

    private mutating func recordChapterIfNew(for sentenceIndex: Int, atUs timeUs: Int64) {
        guard document.sentences.indices.contains(sentenceIndex),
              let chapter = document.sentences[sentenceIndex].chapterTitle,
              recordedChapters.insert(chapter).inserted else { return }
        telemetry.chapterMarkers.append(PrompterChapterMarker(title: chapter, timeUs: timeUs))
    }

    // MARK: - 模糊锚点匹配

    static func matchScore(
        sentence: ScriptSentence,
        normalizedSpoken: String,
        spokenTokens: [String]
    ) -> (ratio: Double, bestAnchor: String?) {
        guard !sentence.anchors.isEmpty else { return (0, nil) }
        var totalWeight = 0.0
        var matchedWeight = 0.0
        var bestAnchor: (text: String, weight: Double)?

        for anchor in sentence.anchors {
            totalWeight += anchor.weight
            let hit: Bool
            if normalizedSpoken.contains(anchor.normalized) {
                hit = true
            } else if anchor.normalized.count >= 4 {
                // 英文或术语容忍 1~2 字符识别偏差（例如 ScreenCaptureKit 听成 ScreenCaptureHit）
                let maxDist = anchor.normalized.count >= 8 ? 2 : 1
                hit = spokenTokens.contains { token in
                    abs(token.count - anchor.normalized.count) <= maxDist
                        && levenshtein(token, anchor.normalized) <= maxDist
                }
            } else {
                hit = false
            }

            if hit {
                matchedWeight += anchor.weight
                if bestAnchor == nil || anchor.weight > bestAnchor!.weight {
                    bestAnchor = (anchor.text, anchor.weight)
                }
            }
        }
        guard totalWeight > 0 else { return (0, nil) }
        return (matchedWeight / totalWeight, bestAnchor?.text)
    }

    static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }

    /// 轻量级 Levenshtein 编辑距离（供离线术语模糊匹配与纠错复用）。
    public static func levenshtein(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var curr = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }
}
