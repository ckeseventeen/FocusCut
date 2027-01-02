import Foundation

/// 发往云端或本地大模型的文本粗剪请求（D15）。
public struct RoughCutRequest: Codable, Equatable, Sendable {
    public var sourceDurationUs: Int64
    public var transcript: Transcript
    public var currentTimeline: Timeline
    public var instructions: String

    public init(
        sourceDurationUs: Int64,
        transcript: Transcript,
        currentTimeline: Timeline,
        instructions: String = "删去口误、重复句和多余停顿，并修正专业名词拼写。"
    ) {
        self.sourceDurationUs = sourceDurationUs
        self.transcript = transcript
        self.currentTimeline = currentTimeline
        self.instructions = instructions
    }
}

/// 大模型返回的一条结构化修改建议。
public enum RoughCutAction: Codable, Equatable, Sendable {
    /// 把闭区间 `[startIndex, endIndex]` 的词对应的音频段标记为删除。
    case cutWordRange(startIndex: Int, endIndex: Int, reason: String)
    /// 修正指定下标词的专业名词拼写（不改变时间戳）。
    case replaceText(wordIndex: Int, corrected: String)

    private enum CodingKeys: String, CodingKey {
        case type, startIndex, endIndex, reason, wordIndex, corrected
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "cut_word_range":
            let start = try container.decode(Int.self, forKey: .startIndex)
            let end = try container.decode(Int.self, forKey: .endIndex)
            let reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? "口误/冗余"
            self = .cutWordRange(startIndex: start, endIndex: end, reason: reason)
        case "replace_text":
            let index = try container.decode(Int.self, forKey: .wordIndex)
            let corrected = try container.decode(String.self, forKey: .corrected)
            self = .replaceText(wordIndex: index, corrected: corrected)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "未知 RoughCutAction 类型：\(type)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .cutWordRange(let startIndex, let endIndex, let reason):
            try container.encode("cut_word_range", forKey: .type)
            try container.encode(startIndex, forKey: .startIndex)
            try container.encode(endIndex, forKey: .endIndex)
            try container.encode(reason, forKey: .reason)
        case .replaceText(let wordIndex, let corrected):
            try container.encode("replace_text", forKey: .type)
            try container.encode(wordIndex, forKey: .wordIndex)
            try container.encode(corrected, forKey: .corrected)
        }
    }
}

/// 大模型返回的粗剪建议集合。
public struct RoughCutSuggestion: Codable, Equatable, Sendable {
    public var actions: [RoughCutAction]
    public var summary: String

    public init(actions: [RoughCutAction], summary: String = "") {
        self.actions = actions
        self.summary = summary
    }
}

/// LLM 与粗剪管线错误。
public enum LLMError: Error, LocalizedError, Equatable, Sendable, CustomStringConvertible {
    case missingAPIKey
    case callLimitExceeded(limit: Int)
    case networkFailed(String)
    case invalidResponse(String)
    case edlValidationFailed([EDLValidationError])

    public var description: String {
        switch self {
        case .missingAPIKey:
            return "系统钥匙串中未配置 LLM API Key"
        case .callLimitExceeded(let limit):
            return "本次会话已达到 LLM 调用上限（\(limit) 次），已自动停止"
        case .networkFailed(let reason):
            return "LLM 请求失败：\(reason)"
        case .invalidResponse(let reason):
            return "LLM 返回结构无法解析：\(reason)"
        case .edlValidationFailed(let errors):
            let detail = errors.prefix(3).map(\.message).joined(separator: "；")
            return detail.isEmpty
                ? "生成的 EDL 未通过校验（共 \(errors.count) 处）"
                : "生成的 EDL 未通过校验（共 \(errors.count) 处）：\(detail)"
        }
    }

    public var errorDescription: String? { description }
}

/// 云端 / 本地大模型统一协议（D15）。
public protocol LLMProvider: Sendable {
    func generateRoughCut(_ request: RoughCutRequest) async throws -> RoughCutSuggestion
}

/// LLM 调用次数限制器（D11）。
public actor LLMUsageLimiter {

    /// 默认会话级共享限流器，防止每次新建客户端绕过单次会话 20 次上限。
    public static let shared = LLMUsageLimiter()

    public let maxCalls: Int
    private(set) var callCount: Int = 0

    public init(maxCalls: Int = AppConstants.llmMaxCallsPerSession) {
        self.maxCalls = max(1, maxCalls)
    }

    public func consumeQuota() throws {
        guard callCount < maxCalls else {
            throw LLMError.callLimitExceeded(limit: maxCalls)
        }
        callCount += 1
    }

    public var remainingCalls: Int {
        max(0, maxCalls - callCount)
    }
}
