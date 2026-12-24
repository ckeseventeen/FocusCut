import Foundation

/// 提案中的单条删减项（支持词索引区间或源微秒区间）。
public struct ProposedCut: Codable, Equatable, Sendable {
    public var sourceStartUs: Int64?
    public var sourceEndUs: Int64?
    public var fromWordIndex: Int?
    public var toWordIndex: Int?
    /// `abandoned_take` / `false_start` / `slip` / `filler` / `silence` / `idle`。
    public var category: String
    public var reason: String
    /// `high` / `medium` / `low`。
    public var confidence: String
    public var screenActionRedundant: Bool?

    public init(
        sourceStartUs: Int64? = nil,
        sourceEndUs: Int64? = nil,
        fromWordIndex: Int? = nil,
        toWordIndex: Int? = nil,
        category: String = "abandoned_take",
        reason: String,
        confidence: String = "high",
        screenActionRedundant: Bool? = nil
    ) {
        self.sourceStartUs = sourceStartUs
        self.sourceEndUs = sourceEndUs
        self.fromWordIndex = fromWordIndex
        self.toWordIndex = toWordIndex
        self.category = category
        self.reason = reason
        self.confidence = confidence
        self.screenActionRedundant = screenActionRedundant
    }
}

/// 提案中的逐字稿修正项（带 `expectedText` 乐观锁）。
public struct ProposedTextReplacement: Codable, Equatable, Sendable {
    public var wordIndex: Int
    public var expectedText: String
    public var replacementText: String
    public var reason: String?

    public init(wordIndex: Int, expectedText: String, replacementText: String, reason: String? = nil) {
        self.wordIndex = wordIndex
        self.expectedText = expectedText
        self.replacementText = replacementText
        self.reason = reason
    }
}

/// Agent 提交的完整剪辑提案。
public struct EditProposal: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var proposalId: String?
    public var projectFingerprint: String
    public var contextFingerprint: String
    public var summary: String
    public var cuts: [ProposedCut]
    public var replacements: [ProposedTextReplacement]
    public var zooms: [Zoom]?
    public var redactions: [RedactionRegion]?

    public init(
        schemaVersion: Int = AppConstants.schemaVersion,
        proposalId: String? = nil,
        projectFingerprint: String,
        contextFingerprint: String,
        summary: String,
        cuts: [ProposedCut] = [],
        replacements: [ProposedTextReplacement] = [],
        zooms: [Zoom]? = nil,
        redactions: [RedactionRegion]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.proposalId = proposalId
        self.projectFingerprint = projectFingerprint
        self.contextFingerprint = contextFingerprint
        self.summary = summary
        self.cuts = cuts
        self.replacements = replacements
        self.zooms = zooms
        self.redactions = redactions
    }
}

/// 提案逐条风险审阅结果。
public struct ProposalItemReview: Codable, Equatable, Sendable {
    public let index: Int
    public let kind: String
    public let defaultChecked: Bool
    public let requiresReview: Bool
    public let flags: [String]
    public let reason: String

    public init(
        index: Int,
        kind: String,
        defaultChecked: Bool,
        requiresReview: Bool,
        flags: [String],
        reason: String
    ) {
        self.index = index
        self.kind = kind
        self.defaultChecked = defaultChecked
        self.requiresReview = requiresReview
        self.flags = flags
        self.reason = reason
    }
}

/// 提案校验报告。
public struct ProposalValidationReport: Codable, Equatable, Sendable {
    public let ok: Bool
    public let fingerprintMatched: Bool
    public let errors: [String]
    public let warnings: [String]
    public let reviews: [ProposalItemReview]
    public let projectedDurationUs: Int64?
    public let projectedCutCount: Int

    public init(
        ok: Bool,
        fingerprintMatched: Bool,
        errors: [String],
        warnings: [String],
        reviews: [ProposalItemReview],
        projectedDurationUs: Int64?,
        projectedCutCount: Int
    ) {
        self.ok = ok
        self.fingerprintMatched = fingerprintMatched
        self.errors = errors
        self.warnings = warnings
        self.reviews = reviews
        self.projectedDurationUs = projectedDurationUs
        self.projectedCutCount = projectedCutCount
    }
}

/// 提案提交回执。
public struct ProposalSubmitReceipt: Codable, Equatable, Sendable {
    public let proposalId: String
    public let storedPath: String
    public let applied: Bool
    public let requiresUserReviewCount: Int
    public let timelineDurationUs: Int64?
    public let warnings: [String]

    public init(
        proposalId: String,
        storedPath: String,
        applied: Bool,
        requiresUserReviewCount: Int,
        timelineDurationUs: Int64?,
        warnings: [String]
    ) {
        self.proposalId = proposalId
        self.storedPath = storedPath
        self.applied = applied
        self.requiresUserReviewCount = requiresUserReviewCount
        self.timelineDurationUs = timelineDurationUs
        self.warnings = warnings
    }
}

/// 提案引擎错误。
public enum EditProposalError: LocalizedError, Sendable {
    case fingerprintMismatch(expectedProject: String, actualProject: String, expectedContext: String, actualContext: String)
    case validationFailed([String])

    public var errorDescription: String? {
        switch self {
        case .fingerprintMismatch:
            return "工程已发生变化，提案指纹失效；请重新运行 context 获取最新状态"
        case .validationFailed(let errors):
            return "提案校验失败：\(errors.joined(separator: "；"))"
        }
    }
}
