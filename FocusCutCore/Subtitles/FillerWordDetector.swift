import Foundation

/// 口头禅/犹豫词分类：明确犹豫词默认建议剪除，语境词默认保留，口吃重复单独标识。
public enum FillerCategory: String, Codable, Equatable, Sendable, CaseIterable {
    case certain
    case contextual
    case stutterRepeat = "stutter_repeat"
}

/// 检测出的单个口头禅或口吃重复候选。
public struct FillerCandidate: Codable, Equatable, Sendable, Identifiable {

    public let id: String
    public let wordIndex: Int
    public let text: String
    public let startUs: Int64
    public let endUs: Int64
    public let category: FillerCategory
    public let overlapsActivity: Bool
    /// 推荐去向：`"cut"` / `"review"` / `"keep"`。
    public let recommendedDecision: String

    public init(
        id: String,
        wordIndex: Int,
        text: String,
        startUs: Int64,
        endUs: Int64,
        category: FillerCategory,
        overlapsActivity: Bool,
        recommendedDecision: String
    ) {
        self.id = id
        self.wordIndex = wordIndex
        self.text = text
        self.startUs = startUs
        self.endUs = endUs
        self.category = category
        self.overlapsActivity = overlapsActivity
        self.recommendedDecision = recommendedDecision
    }
}

/// 口头禅按整词分组检测器与一键粗剪建议生成器。
///
/// 英文严格按整词匹配（不误伤 `summer` / `other` / `umbrella`）；
/// 自动检查鼠标点击/按键重叠以保护正在演示的操作画面。
public enum FillerWordDetector {

    public static let certainChineseFillers: Set<String> = [
        "嗯", "呃", "额", "唔", "嗯嗯", "呃呃", "啊哈"
    ]

    public static let certainEnglishFillers: Set<String> = [
        "um", "uh", "er", "erm", "hmm", "uhh", "umm"
    ]

    public static let contextualChineseFillers: Set<String> = [
        "那个", "就是", "然后", "其实", "就是说", "这个", "反正"
    ]

    public static let contextualEnglishFillers: Set<String> = [
        "like", "so", "actually", "basically", "well"
    ]

    private static let sentenceBreakers: Set<Character> = [
        "。", "！", "？", "!", "?", "；", ";", "，", ",", ".", ":"
    ]

    private static let trimCharacters = CharacterSet.whitespacesAndNewlines
        .union(.punctuationCharacters)
        .union(.symbols)

    /// 归一化单个词用于整词匹配（去除首尾标点与空白并转小写）。
    public static func normalizedToken(_ raw: String) -> String {
        raw.trimmingCharacters(in: trimCharacters).lowercased()
    }

    /// 判断是否为明确犹豫词（整词精确匹配）。
    public static func isCertainFiller(_ raw: String) -> Bool {
        let token = normalizedToken(raw)
        guard !token.isEmpty else { return false }
        return certainChineseFillers.contains(token) || certainEnglishFillers.contains(token)
    }

    /// 判断是否为语境依赖口头禅（默认保留）。
    public static func isContextualFiller(_ raw: String) -> Bool {
        let token = normalizedToken(raw)
        guard !token.isEmpty else { return false }
        return contextualChineseFillers.contains(token) || contextualEnglishFillers.contains(token)
    }

    /// 判断两个相邻词是否构成无标点分隔的口吃重复。
    ///
    /// 单字中文叠词（如「陆陆续续」「七七八八」「问问」「看看」「刚刚」）属于正常汉语构词，
    /// 不应被误判为口吃重复。
    public static func isStutterRepeat(previous: Word, current: Word) -> Bool {
        let prevTrimmed = previous.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let lastChar = prevTrimmed.last, !sentenceBreakers.contains(lastChar) else {
            return false
        }
        let gap = current.startUs - previous.endUs
        guard gap >= 0, gap <= AppConstants.stutterRepeatMaxGapUs else {
            return false
        }
        let prevNorm = normalizedToken(previous.text)
        let currNorm = normalizedToken(current.text)
        guard !prevNorm.isEmpty, prevNorm == currNorm else {
            return false
        }
        if prevNorm.count == 1, let scalar = prevNorm.unicodeScalars.first, isCJKIdeograph(scalar) {
            return false
        }
        return true
    }

    private static func isCJKIdeograph(_ scalar: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }

    /// 扫描逐字稿中的全部口头禅候选与活动重叠状态。
    public static func detect(
        in transcript: Transcript,
        mouseEvents: [MouseEvent] = []
    ) -> [FillerCandidate] {
        let activityTimes = mouseEvents
            .filter { $0.type == .leftDown || $0.type == .keyDown || $0.type == .zoomBookmark }
            .map(\.tUs)
            .sorted()

        var candidates: [FillerCandidate] = []
        var counter = 1

        for (index, word) in transcript.words.enumerated() {
            let category: FillerCategory?
            if isCertainFiller(word.text) {
                category = .certain
            } else if index > 0 && isStutterRepeat(previous: transcript.words[index - 1], current: word) {
                category = .stutterRepeat
            } else if isContextualFiller(word.text) {
                category = .contextual
            } else {
                category = nil
            }

            guard let category else { continue }

            let pad = AppConstants.idleActivityPaddingUs
            let overlaps = hasActivity(
                in: (word.startUs - pad)...(word.endUs + pad),
                sortedTimes: activityTimes
            )
            let decision: String
            if overlaps {
                decision = "review"
            } else if category == .certain || category == .stutterRepeat {
                decision = "cut"
            } else {
                decision = "keep"
            }

            candidates.append(FillerCandidate(
                id: String(format: "filler_%04d", counter),
                wordIndex: index,
                text: word.text,
                startUs: word.startUs,
                endUs: word.endUs,
                category: category,
                overlapsActivity: overlaps,
                recommendedDecision: decision
            ))
            counter += 1
        }

        return candidates
    }

    /// 将命中的口头禅候选转换为可供 `RoughCutApplier` 应用的粗剪建议（合并相邻词索引）。
    public static func buildRoughCutSuggestion(
        from transcript: Transcript,
        mouseEvents: [MouseEvent] = [],
        includeContextual: Bool = false,
        protectActiveInteractions: Bool = true
    ) -> RoughCutSuggestion {
        let candidates = detect(in: transcript, mouseEvents: mouseEvents)
        let selected = candidates.filter { candidate in
            if protectActiveInteractions && candidate.overlapsActivity {
                return false
            }
            switch candidate.category {
            case .certain, .stutterRepeat:
                return true
            case .contextual:
                return includeContextual
            }
        }

        let protectedCount = candidates.filter {
            ($0.category == .certain || $0.category == .stutterRepeat) && $0.overlapsActivity
        }.count

        guard !selected.isEmpty else {
            let note = protectedCount > 0
                ? "检测到 \(protectedCount) 处口头禅与点击/按键操作重叠，已保护跳过"
                : "未检测到可安全自动清理的口头禅"
            return RoughCutSuggestion(actions: [], summary: note)
        }

        let sortedIndices = selected.map(\.wordIndex).sorted()
        var ranges: [(start: Int, end: Int)] = []
        var rangeStart = sortedIndices[0]
        var rangeEnd = sortedIndices[0]

        for idx in sortedIndices.dropFirst() {
            if idx == rangeEnd + 1 {
                rangeEnd = idx
            } else {
                ranges.append((rangeStart, rangeEnd))
                rangeStart = idx
                rangeEnd = idx
            }
        }
        ranges.append((rangeStart, rangeEnd))

        let actions: [RoughCutAction] = ranges.map { range in
            let snippet = transcript.words[range.start...range.end].map(\.text).joined()
            return .cutWordRange(
                startIndex: range.start,
                endIndex: range.end,
                reason: "清理口头禅「\(snippet)」"
            )
        }

        var summary = "口头禅清理：共标记 \(selected.count) 词（\(actions.count) 处）"
        if protectedCount > 0 && protectActiveInteractions {
            summary += "，跳过 \(protectedCount) 处操作重叠词"
        }
        return RoughCutSuggestion(actions: actions, summary: summary)
    }

    private static func hasActivity(in window: ClosedRange<Int64>, sortedTimes: [Int64]) -> Bool {
        guard !sortedTimes.isEmpty else { return false }
        var low = 0
        var high = sortedTimes.count
        while low < high {
            let mid = low + (high - low) / 2
            if sortedTimes[mid] < window.lowerBound {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low < sortedTimes.count && sortedTimes[low] <= window.upperBound
    }
}
