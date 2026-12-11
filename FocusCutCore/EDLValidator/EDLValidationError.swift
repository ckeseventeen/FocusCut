import Foundation

/// 校验器错误码。
///
/// 每个错误码对应 spec.md §6.3 里的一条约束（或一条通用的结构约束），
/// 便于调用方按码分支处理，而不是去匹配错误文案。
public enum EDLValidationCode: String, Codable, Equatable, Sendable, CaseIterable {

    // 结构层：JSON 本身或字段形状不对
    /// JSON 无法解析，或顶层不是对象。
    case malformedJSON = "E001"
    /// 缺少必填字段。
    case missingField = "E002"
    /// 出现了 spec 未定义的字段。
    case unknownField = "E003"
    /// 字段类型不对（例如时间字段传了字符串）。
    case typeMismatch = "E004"
    /// 枚举取值不在允许集合内（`status` / `layout` / `easing`）。
    case invalidEnumValue = "E005"
    /// `schemaVersion` 不是本版本能读的值。
    ///
    /// 依据 D1：格式变更必须写迁移函数。读到未知版本时拒绝解析，
    /// 而不是按当前格式硬解——那样会静默丢字段。
    case unsupportedSchemaVersion = "E007"

    // 时间层
    /// 时间超出 `[0, sourceDurationUs]` 范围。
    case timeOutOfRange = "E101"
    /// `start >= end`。
    case startNotBeforeEnd = "E102"
    /// segments 没有按 `sourceStartUs` 升序。
    case segmentsNotAscending = "E103"
    /// 相邻 segments 重叠。
    case segmentsOverlap = "E104"
    /// 相邻 segments 之间有空洞。
    case segmentsHaveGap = "E105"

    // 缩放层
    /// zoom 没有完整落在某个 `keep` 段内。
    case zoomOutsideKeepSegment = "E201"
    /// `targetPoint` 的 x 或 y 超出 `[0.0, 1.0]`。
    case targetPointOutOfRange = "E202"
    /// `scale` 超出允许范围。
    case scaleOutOfRange = "E203"
}

/// 一条结构化校验错误。
///
/// 三要素：错误码 + JSON 路径 + 人类可读说明。绝不抛裸字符串。
public struct EDLValidationError: Codable, Equatable, Sendable, CustomStringConvertible {

    /// 错误码。
    public let code: EDLValidationCode

    /// 出错位置的 JSON 路径，例如 `segments[1].sourceEndUs`；顶层错误为 `$`。
    public let path: String

    /// 人类可读说明，包含实际值和期望值。
    public let message: String

    public init(code: EDLValidationCode, path: String, message: String) {
        self.code = code
        self.path = path
        self.message = message
    }

    public var description: String {
        "[\(code.rawValue)] \(path): \(message)"
    }
}

/// 校验结果。
public struct EDLValidationResult: Codable, Equatable, Sendable {

    /// 全部错误。空数组表示通过。
    public let errors: [EDLValidationError]

    public init(errors: [EDLValidationError]) {
        self.errors = errors
    }

    /// 是否通过校验（没有任何错误）。
    public var isValid: Bool {
        errors.isEmpty
    }

    /// 出现过的错误码集合（去重），方便调用方快速判断是哪一类问题。
    public var codes: Set<EDLValidationCode> {
        Set(errors.map(\.code))
    }
}
