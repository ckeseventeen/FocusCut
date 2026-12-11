import Foundation

/// `transcript.json` 的模型（spec.md §6.5）——字级时间戳文稿。
///
/// 词级时间戳只用来决定「删不删」，刀位由音频能量包络决定（D7）：
/// Whisper 的词级时间戳有系统性偏移，直接照词表落刀会切掉半个字。
public struct Transcript: Codable, Equatable, Sendable {

    public var schemaVersion: Int
    /// 语言代码，例如 `zh`。
    public var language: String
    /// 转写模型标识，例如 `openai_whisper-large-v3`。
    public var model: String
    public var words: [Word]
    /// 检测到的静音段（微秒）。
    public var silences: [Silence]

    public init(
        schemaVersion: Int = AppConstants.schemaVersion,
        language: String,
        model: String,
        words: [Word],
        silences: [Silence] = []
    ) {
        self.schemaVersion = schemaVersion
        self.language = language
        self.model = model
        self.words = words
        self.silences = silences
    }
}

/// 一个词及其时间边界。
public struct Word: Codable, Equatable, Sendable {
    public var text: String
    public var startUs: Int64
    public var endUs: Int64
    /// ASR 置信度，`[0.0, 1.0]`。
    public var confidence: Double

    public init(text: String, startUs: Int64, endUs: Int64, confidence: Double) {
        self.text = text
        self.startUs = startUs
        self.endUs = endUs
        self.confidence = confidence
    }

    /// 本词的源时间区间。
    public var range: TimeRange {
        TimeRange(startUs: startUs, endUs: endUs)
    }
}

/// 一段静音。
public struct Silence: Codable, Equatable, Sendable {
    public var startUs: Int64
    public var endUs: Int64

    public init(startUs: Int64, endUs: Int64) {
        self.startUs = startUs
        self.endUs = endUs
    }

    /// 本静音段的源时间区间。
    public var range: TimeRange {
        TimeRange(startUs: startUs, endUs: endUs)
    }

    /// 静音段中点（微秒，向下取整）。
    public var midpointUs: Int64 {
        startUs + (endUs - startUs) / 2
    }
}
