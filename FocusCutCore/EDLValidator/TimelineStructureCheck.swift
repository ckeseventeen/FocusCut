import Foundation

/// 结构层校验：JSON 能不能按 spec.md §6.3 的形状读出来。
///
/// 语义层（时间范围、顺序、缩放归属）由 ``EDLValidator`` 负责。
/// 这一层只关心形状：字段在不在、类型对不对、枚举值合不合法。
///
/// 之所以不直接用 `JSONDecoder` 的报错：`DecodingError` 的 `codingPath` 是 `[CodingKey]`，
/// 要转成可读 JSON 路径得自己拼，而且它遇到第一个错就抛，拿不到全部错误。
/// 这里先用 `JSONSerialization` 走一遍形状，把所有结构错误一次收齐。
enum TimelineStructureCheck {

    /// 顶层允许的字段。
    private static let rootFields: Set<String> = ["schemaVersion", "segments", "zooms"]

    /// segment 允许的字段。
    private static let segmentFields: Set<String> = [
        "id", "sourceStartUs", "sourceEndUs", "status", "reason", "layout", "audioFadeUs"
    ]

    /// zoom 允许的字段。
    private static let zoomFields: Set<String> = [
        "id", "sourceStartUs", "sourceEndUs", "targetPoint", "scale", "easing"
    ]

    /// targetPoint 允许的字段。
    private static let targetPointFields: Set<String> = ["x", "y"]

    /// 检查一个已解析的 JSON 对象。
    ///
    /// - Returns: 结构层错误列表，空数组表示形状合法。
    static func check(root: Any) -> [EDLValidationError] {
        var errors: [EDLValidationError] = []

        guard let object = root as? [String: Any] else {
            return [EDLValidationError(
                code: .malformedJSON,
                path: "$",
                message: "顶层必须是 JSON 对象，实际是 \(describe(root))"
            )]
        }

        checkUnknownFields(object, allowed: rootFields, basePath: "$", into: &errors)

        // schemaVersion：必须是本版本能读的值（D1）。
        switch object["schemaVersion"] {
        case .none:
            errors.append(EDLValidationError(
                code: .missingField, path: "$.schemaVersion", message: "缺少必填字段 schemaVersion"
            ))
        case .some(let value):
            if let version = intValue(value) {
                if version != AppConstants.schemaVersion {
                    errors.append(EDLValidationError(
                        code: .unsupportedSchemaVersion,
                        path: "$.schemaVersion",
                        message: "schemaVersion=\(version)，本版本只支持 \(AppConstants.schemaVersion)；"
                            + "需要先写迁移函数才能读这个工程"
                    ))
                }
            } else {
                errors.append(EDLValidationError(
                    code: .typeMismatch,
                    path: "$.schemaVersion",
                    message: "schemaVersion 必须是整数，实际是 \(describe(value))"
                ))
            }
        }

        checkSegments(object["segments"], into: &errors)
        checkZooms(object["zooms"], into: &errors)

        return errors
    }

    // MARK: - segments

    private static func checkSegments(_ value: Any?, into errors: inout [EDLValidationError]) {
        guard let value else {
            errors.append(EDLValidationError(
                code: .missingField, path: "$.segments", message: "缺少必填字段 segments"
            ))
            return
        }
        guard let array = value as? [Any] else {
            errors.append(EDLValidationError(
                code: .typeMismatch, path: "$.segments", message: "segments 必须是数组，实际是 \(describe(value))"
            ))
            return
        }

        for (index, element) in array.enumerated() {
            let path = "$.segments[\(index)]"
            guard let segment = element as? [String: Any] else {
                errors.append(EDLValidationError(
                    code: .typeMismatch, path: path, message: "segment 必须是对象，实际是 \(describe(element))"
                ))
                continue
            }

            checkUnknownFields(segment, allowed: segmentFields, basePath: path, into: &errors)
            requireString(segment, "id", basePath: path, into: &errors)
            requireInt(segment, "sourceStartUs", basePath: path, into: &errors)
            requireInt(segment, "sourceEndUs", basePath: path, into: &errors)
            requireEnum(
                segment, "status", allowed: SchemaLimits.allowedStatuses,
                basePath: path, into: &errors
            )
            optionalString(segment, "reason", basePath: path, into: &errors)
            optionalEnum(
                segment, "layout", allowed: SchemaLimits.allowedLayouts,
                basePath: path, into: &errors
            )
            optionalInt(segment, "audioFadeUs", basePath: path, into: &errors)
        }
    }

    // MARK: - zooms

    private static func checkZooms(_ value: Any?, into errors: inout [EDLValidationError]) {
        guard let value else {
            errors.append(EDLValidationError(
                code: .missingField, path: "$.zooms", message: "缺少必填字段 zooms"
            ))
            return
        }
        guard let array = value as? [Any] else {
            errors.append(EDLValidationError(
                code: .typeMismatch, path: "$.zooms", message: "zooms 必须是数组，实际是 \(describe(value))"
            ))
            return
        }

        for (index, element) in array.enumerated() {
            let path = "$.zooms[\(index)]"
            guard let zoom = element as? [String: Any] else {
                errors.append(EDLValidationError(
                    code: .typeMismatch, path: path, message: "zoom 必须是对象，实际是 \(describe(element))"
                ))
                continue
            }

            checkUnknownFields(zoom, allowed: zoomFields, basePath: path, into: &errors)
            requireString(zoom, "id", basePath: path, into: &errors)
            requireInt(zoom, "sourceStartUs", basePath: path, into: &errors)
            requireInt(zoom, "sourceEndUs", basePath: path, into: &errors)
            requireEnum(zoom, "easing", allowed: SchemaLimits.allowedEasings, basePath: path, into: &errors)

            // scale：必须是数字（整数也接受，JSON 没有区分 2 和 2.0 的必要）。
            if let raw = zoom["scale"] {
                if doubleValue(raw) == nil {
                    errors.append(EDLValidationError(
                        code: .typeMismatch,
                        path: "\(path).scale",
                        message: "scale 必须是数字，实际是 \(describe(raw))"
                    ))
                }
            } else {
                errors.append(EDLValidationError(
                    code: .missingField, path: "\(path).scale", message: "缺少必填字段 scale"
                ))
            }

            checkTargetPoint(zoom["targetPoint"], basePath: "\(path).targetPoint", into: &errors)
        }
    }

    private static func checkTargetPoint(_ value: Any?, basePath: String, into errors: inout [EDLValidationError]) {
        guard let value else {
            errors.append(EDLValidationError(
                code: .missingField, path: basePath, message: "缺少必填字段 targetPoint"
            ))
            return
        }
        guard let point = value as? [String: Any] else {
            errors.append(EDLValidationError(
                code: .typeMismatch, path: basePath, message: "targetPoint 必须是对象，实际是 \(describe(value))"
            ))
            return
        }

        checkUnknownFields(point, allowed: targetPointFields, basePath: basePath, into: &errors)
        for axis in ["x", "y"] {
            let path = "\(basePath).\(axis)"
            guard let raw = point[axis] else {
                errors.append(EDLValidationError(
                    code: .missingField, path: path, message: "缺少必填字段 \(axis)"
                ))
                continue
            }
            if doubleValue(raw) == nil {
                errors.append(EDLValidationError(
                    code: .typeMismatch, path: path, message: "\(axis) 必须是数字，实际是 \(describe(raw))"
                ))
            }
        }
    }

    // MARK: - 字段检查工具

    private static func checkUnknownFields(
        _ object: [String: Any],
        allowed: Set<String>,
        basePath: String,
        into errors: inout [EDLValidationError]
    ) {
        for key in object.keys.sorted() where !allowed.contains(key) {
            errors.append(EDLValidationError(
                code: .unknownField,
                path: "\(basePath).\(key)",
                message: "未知字段 '\(key)'；允许的字段：\(allowed.sorted().joined(separator: ", "))"
            ))
        }
    }

    private static func requireString(
        _ object: [String: Any], _ key: String, basePath: String, into errors: inout [EDLValidationError]
    ) {
        guard let raw = object[key] else {
            errors.append(EDLValidationError(
                code: .missingField, path: "\(basePath).\(key)", message: "缺少必填字段 \(key)"
            ))
            return
        }
        guard raw is String else {
            errors.append(EDLValidationError(
                code: .typeMismatch,
                path: "\(basePath).\(key)",
                message: "\(key) 必须是字符串，实际是 \(describe(raw))"
            ))
            return
        }
    }

    private static func optionalString(
        _ object: [String: Any], _ key: String, basePath: String, into errors: inout [EDLValidationError]
    ) {
        guard let raw = object[key], !(raw is NSNull) else { return }
        guard raw is String else {
            errors.append(EDLValidationError(
                code: .typeMismatch,
                path: "\(basePath).\(key)",
                message: "\(key) 必须是字符串，实际是 \(describe(raw))"
            ))
            return
        }
    }

    /// 必填的时间字段：必须是整数（D2 禁止浮点时间）。
    ///
    /// 传 `1250000.0` 这种浮点写法会被拒绝——JSON 层面就守住「时间不用浮点」。
    private static func requireInt(
        _ object: [String: Any], _ key: String, basePath: String, into errors: inout [EDLValidationError]
    ) {
        guard let raw = object[key] else {
            errors.append(EDLValidationError(
                code: .missingField, path: "\(basePath).\(key)", message: "缺少必填字段 \(key)"
            ))
            return
        }
        guard intValue(raw) != nil else {
            errors.append(EDLValidationError(
                code: .typeMismatch,
                path: "\(basePath).\(key)",
                message: "\(key) 必须是整数微秒，实际是 \(describe(raw))"
            ))
            return
        }
    }

    private static func optionalInt(
        _ object: [String: Any], _ key: String, basePath: String, into errors: inout [EDLValidationError]
    ) {
        guard let raw = object[key], !(raw is NSNull) else { return }
        guard intValue(raw) != nil else {
            errors.append(EDLValidationError(
                code: .typeMismatch,
                path: "\(basePath).\(key)",
                message: "\(key) 必须是整数微秒，实际是 \(describe(raw))"
            ))
            return
        }
    }

    private static func requireEnum(
        _ object: [String: Any], _ key: String, allowed: Set<String>,
        basePath: String, into errors: inout [EDLValidationError]
    ) {
        guard let raw = object[key] else {
            errors.append(EDLValidationError(
                code: .missingField, path: "\(basePath).\(key)", message: "缺少必填字段 \(key)"
            ))
            return
        }
        guard let text = raw as? String else {
            errors.append(EDLValidationError(
                code: .typeMismatch,
                path: "\(basePath).\(key)",
                message: "\(key) 必须是字符串，实际是 \(describe(raw))"
            ))
            return
        }
        guard allowed.contains(text) else {
            errors.append(EDLValidationError(
                code: .invalidEnumValue,
                path: "\(basePath).\(key)",
                message: "\(key)='\(text)' 不合法；允许的取值：\(allowed.sorted().joined(separator: ", "))"
            ))
            return
        }
    }

    private static func optionalEnum(
        _ object: [String: Any], _ key: String, allowed: Set<String>,
        basePath: String, into errors: inout [EDLValidationError]
    ) {
        guard let raw = object[key], !(raw is NSNull) else { return }
        guard let text = raw as? String else {
            errors.append(EDLValidationError(
                code: .typeMismatch,
                path: "\(basePath).\(key)",
                message: "\(key) 必须是字符串，实际是 \(describe(raw))"
            ))
            return
        }
        guard allowed.contains(text) else {
            errors.append(EDLValidationError(
                code: .invalidEnumValue,
                path: "\(basePath).\(key)",
                message: "\(key)='\(text)' 不合法；允许的取值：\(allowed.sorted().joined(separator: ", "))"
            ))
            return
        }
    }

    // MARK: - 取值与描述

    /// 取出整数值；非整数（浮点、字符串、布尔）一律返回 nil。
    ///
    /// `NSNumber` 不区分 `1` 和 `1.0`，所以要靠 `CFNumberIsFloatType` 判断原始类型。
    private static func intValue(_ value: Any) -> Int64? {
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        guard !CFNumberIsFloatType(number) else { return nil }
        return number.int64Value
    }

    /// 取出浮点值；整数也接受。
    private static func doubleValue(_ value: Any) -> Double? {
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        return number.doubleValue
    }

    /// 给报错用的值描述。
    private static func describe(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return "布尔值" }
            return CFNumberIsFloatType(number) ? "浮点数 \(number.doubleValue)" : "整数 \(number.int64Value)"
        }
        if let text = value as? String { return "字符串 \"\(text)\"" }
        if value is [Any] { return "数组" }
        if value is [String: Any] { return "对象" }
        return String(describing: value)
    }
}
