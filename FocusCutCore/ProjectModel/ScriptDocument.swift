import Foundation

/// 提词器运行模式。
public enum PrompterMode: String, Codable, Equatable, Sendable, CaseIterable {
    /// 逐字稿模式：语音锚点跟随 + 自由发挥自动悬停回接。
    case script
    /// 提纲提示词模式：仅显示核心要点词，靠关键词或单键切换。
    case cueCards = "cue_cards"
    /// 匀速兜底模式：按固定 WPM 平滑滚动，不依赖麦克风识别。
    case autoScroll = "auto_scroll"
}

/// 提词器单句中的高权重锚点词。
public struct ScriptAnchor: Codable, Equatable, Sendable {
    public var text: String
    public var normalized: String
    public var weight: Double
    public var isTechnicalTerm: Bool

    public init(text: String, normalized: String, weight: Double, isTechnicalTerm: Bool = false) {
        self.text = text
        self.normalized = normalized
        self.weight = weight
        self.isTechnicalTerm = isTechnicalTerm
    }
}

/// 提词脚本中的单个句子单元。
public struct ScriptSentence: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var index: Int
    public var chapterTitle: String?
    public var text: String
    public var anchors: [ScriptAnchor]
    public var cueKeywords: [String]

    public init(
        id: String,
        index: Int,
        chapterTitle: String? = nil,
        text: String,
        anchors: [ScriptAnchor],
        cueKeywords: [String]
    ) {
        self.id = id
        self.index = index
        self.chapterTitle = chapterTitle
        self.text = text
        self.anchors = anchors
        self.cueKeywords = cueKeywords
    }
}

/// 工程绑定的结构化提词脚本（落盘至 `data/script.json`）。
public struct ScriptDocument: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var title: String
    public var mode: PrompterMode
    public var rawMarkdown: String
    public var sentences: [ScriptSentence]
    public var chapters: [String]

    public init(
        schemaVersion: Int = AppConstants.schemaVersion,
        title: String = "未命名脚本",
        mode: PrompterMode = .script,
        rawMarkdown: String,
        sentences: [ScriptSentence],
        chapters: [String]
    ) {
        self.schemaVersion = schemaVersion
        self.title = title
        self.mode = mode
        self.rawMarkdown = rawMarkdown
        self.sentences = sentences
        self.chapters = chapters
    }

    /// 供 Apple 离线语音识别 `contextualStrings` 注入的专业术语词表。
    public var technicalVocabulary: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for sentence in sentences {
            for anchor in sentence.anchors where anchor.isTechnicalTerm {
                if seen.insert(anchor.normalized).inserted {
                    result.append(anchor.text)
                }
            }
        }
        return result
    }

    /// 将 Markdown 提词稿解析为带章节、句子和高权重锚点词的结构化脚本。
    public static func parse(
        markdown: String,
        title: String = "录制脚本",
        mode: PrompterMode = .script
    ) -> ScriptDocument {
        let lines = markdown.components(separatedBy: .newlines)
        var currentChapter: String?
        var chapters: [String] = []
        var sentences: [ScriptSentence] = []
        var docTitle = title

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if trimmed.hasPrefix("#") {
                let heading = trimmed.drop(while: { $0 == "#" || $0 == " " })
                let headingText = String(heading).trimmingCharacters(in: .whitespaces)
                guard !headingText.isEmpty else { continue }
                if trimmed.hasPrefix("# ") && docTitle == title {
                    docTitle = headingText
                }
                currentChapter = headingText
                if !chapters.contains(headingText) {
                    chapters.append(headingText)
                }
                continue
            }

            let cleanedLine = stripListPrefix(trimmed)
            let splitParts = splitSentences(cleanedLine)
            for part in splitParts {
                let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let idx = sentences.count
                let anchors = extractAnchors(from: text)
                let cues = Array(anchors.sorted { $0.weight > $1.weight }.prefix(4).map(\.text))
                sentences.append(ScriptSentence(
                    id: String(format: "sent_%04d", idx + 1),
                    index: idx,
                    chapterTitle: currentChapter,
                    text: text,
                    anchors: anchors,
                    cueKeywords: cues
                ))
            }
        }

        return ScriptDocument(
            title: docTitle,
            mode: mode,
            rawMarkdown: markdown,
            sentences: sentences,
            chapters: chapters
        )
    }

    private static func stripListPrefix(_ line: String) -> String {
        for prefix in ["- ", "* ", "• "] {
            if line.hasPrefix(prefix) {
                return String(line.dropFirst(prefix.count))
            }
        }
        return line
    }

    private static func splitSentences(_ text: String) -> [String] {
        let delimiters: Set<Character> = ["。", "！", "？", "!", "?", "；", ";"]
        var results: [String] = []
        var buffer = ""
        for ch in text {
            buffer.append(ch)
            if delimiters.contains(ch) {
                let piece = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { results.append(contentsOf: splitOverlongClause(piece)) }
                buffer = ""
            }
        }
        let remainder = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty { results.append(contentsOf: splitOverlongClause(remainder)) }
        return results
    }

    private static func splitOverlongClause(_ sentence: String) -> [String] {
        guard sentence.count > AppConstants.prompterSoftClauseMaxChars else {
            return [sentence]
        }
        let commaDelimiters: Set<Character> = ["，", ",", "、"]
        let chars = Array(sentence)
        var chunks: [String] = []
        var buffer = ""
        for (idx, ch) in chars.enumerated() {
            buffer.append(ch)
            let remaining = chars.count - idx - 1
            if commaDelimiters.contains(ch), buffer.count >= 24, remaining >= 16 {
                let piece = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { chunks.append(piece) }
                buffer = ""
            }
        }
        let remainder = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty { chunks.append(remainder) }
        return chunks.isEmpty ? [sentence] : chunks
    }

    private static let stopWords: Set<String> = [
        "我们", "大家", "这里", "这个", "那个", "其实", "然后", "就是", "可以", "一下",
        "因为", "所以", "如果", "但是", "还是", "或者", "非常", "比较", "已经", "现在",
        "the", "and", "for", "that", "this", "with", "from", "have", "will", "into", "just"
    ]

    /// 提取高权重锚点词：保留英文/代码标识、数字和中文实词双字片段，过滤虚词。
    public static func extractAnchors(from sentence: String) -> [ScriptAnchor] {
        var anchors: [ScriptAnchor] = []
        var seen = Set<String>()

        // 1. 提取英文、数字与代码标识符（如 ScreenCaptureKit, timeline.json, -14）
        var latinBuffer = ""
        func flushLatin() {
            guard !latinBuffer.isEmpty else { return }
            let token = latinBuffer.trimmingCharacters(in: CharacterSet(charactersIn: "._-/"))
            latinBuffer = ""
            guard token.count >= 2 else { return }
            let lower = token.lowercased()
            guard !stopWords.contains(lower), seen.insert(lower).inserted else { return }
            let hasLetter = token.contains(where: \.isLetter)
            let hasDigit = token.contains(where: \.isNumber)
            let upperCount = token.filter(\.isUppercase).count
            let hasInternalUpper = token.dropFirst().contains(where: \.isUppercase)
            let isTech = hasLetter && (
                token.contains(".")
                || token.contains("_")
                || token.contains("-")
                || hasInternalUpper
                || upperCount >= 2
                || hasDigit
            )
            anchors.append(ScriptAnchor(
                text: token,
                normalized: lower,
                weight: isTech ? 2.0 : 1.3,
                isTechnicalTerm: isTech
            ))
        }

        // 2. 提取连续中文块，按 2 字滑动切词作为局部容错锚点。
        var cjkBuffer: [Character] = []
        func flushCJK() {
            guard !cjkBuffer.isEmpty else { return }
            defer { cjkBuffer.removeAll(keepingCapacity: true) }
            if cjkBuffer.count == 1 {
                let s = String(cjkBuffer)
                if seen.insert(s).inserted {
                    anchors.append(ScriptAnchor(text: s, normalized: s, weight: 0.6))
                }
                return
            }
            var i = 0
            while i < cjkBuffer.count - 1 {
                let gram = String(cjkBuffer[i...(i + 1)])
                if !stopWords.contains(gram) && seen.insert(gram).inserted {
                    anchors.append(ScriptAnchor(text: gram, normalized: gram, weight: 1.0))
                }
                i += 1
            }
        }

        for scalar in sentence.unicodeScalars {
            let ch = Character(scalar)
            if scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || ch == "." || ch == "_" || ch == "-") {
                flushCJK()
                latinBuffer.append(ch)
            } else if isCJK(scalar) {
                flushLatin()
                cjkBuffer.append(ch)
            } else {
                flushLatin()
                flushCJK()
            }
        }
        flushLatin()
        flushCJK()

        return anchors
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }
}

/// 录制期提词器命中某句锚点的时间记录（微秒 `Int64`）。
public struct PrompterAnchorHit: Codable, Equatable, Sendable {
    public var sentenceIndex: Int
    public var matchedAnchor: String
    public var timeUs: Int64

    public init(sentenceIndex: Int, matchedAnchor: String, timeUs: Int64) {
        self.sentenceIndex = sentenceIndex
        self.matchedAnchor = matchedAnchor
        self.timeUs = timeUs
    }
}

/// 录制期自动记录的章节时间标记。
public struct PrompterChapterMarker: Codable, Equatable, Sendable {
    public var title: String
    public var timeUs: Int64

    public init(title: String, timeUs: Int64) {
        self.title = title
        self.timeUs = timeUs
    }
}

/// 录制期记录的一段自由发挥（偏离原稿）时间区间（微秒 `Int64`）。
public struct OffScriptInterval: Codable, Equatable, Sendable {
    public var startUs: Int64
    public var endUs: Int64

    public init(startUs: Int64, endUs: Int64) {
        self.startUs = startUs
        self.endUs = endUs
    }

    public var timeRange: TimeRange {
        TimeRange(startUs: startUs, endUs: endUs)
    }
}

/// 录制期提词器遥测数据（落盘至 `data/prompter_telemetry.json`），供后期 AI 粗剪复用。
public struct PrompterTelemetry: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var anchorHits: [PrompterAnchorHit]
    public var offScriptIntervals: [OffScriptInterval]
    public var chapterMarkers: [PrompterChapterMarker]

    public init(
        schemaVersion: Int = AppConstants.schemaVersion,
        anchorHits: [PrompterAnchorHit] = [],
        offScriptIntervals: [OffScriptInterval] = [],
        chapterMarkers: [PrompterChapterMarker] = []
    ) {
        self.schemaVersion = schemaVersion
        self.anchorHits = anchorHits
        self.offScriptIntervals = offScriptIntervals
        self.chapterMarkers = chapterMarkers
    }
}
