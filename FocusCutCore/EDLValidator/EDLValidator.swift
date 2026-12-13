import Foundation

/// EDL 校验器（D8：校验前置）。
///
/// LLM 或人工产生的 `timeline.json` 必须通过校验才允许落盘；校验失败时磁盘上的原文件保持不变。
///
/// 分两层：
/// - 结构层（``TimelineStructureCheck``）：字段在不在、类型对不对、枚举值合不合法
/// - 语义层（本类型）：时间范围、segments 顺序与衔接、zoom 归属、缩放参数范围
///
/// 校验器**只读不写**：所有入口都不修改任何文件。
public enum EDLValidator {

    /// 校验 `timeline.json` 的原始字节。
    ///
    /// - Parameters:
    ///   - data: `timeline.json` 的内容。
    ///   - sourceDurationUs: 源素材总时长（来自 `project.json`），用于范围检查。
    /// - Returns: 全部错误；空数组表示通过。
    public static func validate(data: Data, sourceDurationUs: Int64) -> EDLValidationResult {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return EDLValidationResult(errors: [EDLValidationError(
                code: .malformedJSON,
                path: "$",
                message: "JSON 解析失败：\(error.localizedDescription)"
            )])
        }

        let structureErrors = TimelineStructureCheck.check(root: root)
        guard structureErrors.isEmpty else {
            // 形状不对就没法安全解码，语义层直接跳过。
            return EDLValidationResult(errors: structureErrors)
        }

        let decoder = JSONDecoder()
        let timeline: Timeline
        do {
            timeline = try decoder.decode(Timeline.self, from: data)
        } catch {
            // 结构层已通过却解码失败，说明 spec 与模型不一致——这是代码 bug，不是数据问题。
            return EDLValidationResult(errors: [EDLValidationError(
                code: .malformedJSON,
                path: "$",
                message: "结构校验通过但无法解码为 Timeline（\(error)）；这是校验器与模型的实现不一致，需要修代码"
            )])
        }

        return validate(timeline: timeline, sourceDurationUs: sourceDurationUs)
    }

    /// 校验已解码的 `Timeline`。
    public static func validate(timeline: Timeline, sourceDurationUs: Int64) -> EDLValidationResult {
        var errors: [EDLValidationError] = []

        if timeline.schemaVersion != AppConstants.schemaVersion {
            errors.append(EDLValidationError(
                code: .unsupportedSchemaVersion,
                path: "$.schemaVersion",
                message: "schemaVersion=\(timeline.schemaVersion)，本版本只支持 \(AppConstants.schemaVersion)；"
                    + "需要先写迁移函数才能读这个工程"
            ))
        }

        checkSegments(timeline.segments, sourceDurationUs: sourceDurationUs, into: &errors)
        checkZooms(
            timeline.zooms, segments: timeline.segments,
            sourceDurationUs: sourceDurationUs, into: &errors
        )

        return EDLValidationResult(errors: errors)
    }

    // MARK: - segments

    private static func checkSegments(
        _ segments: [Segment], sourceDurationUs: Int64, into errors: inout [EDLValidationError]
    ) {
        for (index, segment) in segments.enumerated() {
            let path = "$.segments[\(index)]"
            checkRange(
                startUs: segment.sourceStartUs, endUs: segment.sourceEndUs,
                sourceDurationUs: sourceDurationUs, path: path, into: &errors
            )
            if let fadeUs = segment.audioFadeUs, fadeUs < 0 {
                errors.append(EDLValidationError(
                    code: .timeOutOfRange,
                    path: "\(path).audioFadeUs",
                    message: "audioFadeUs=\(fadeUs) 不能为负数"
                ))
            }
        }

        // 相邻段之间：升序、不重叠、不留空洞（spec.md §6.3）。
        for index in 1..<max(segments.count, 1) where segments.count > 1 {
            let previous = segments[index - 1]
            let current = segments[index]
            let path = "$.segments[\(index)]"

            if current.sourceStartUs < previous.sourceStartUs {
                errors.append(EDLValidationError(
                    code: .segmentsNotAscending,
                    path: "\(path).sourceStartUs",
                    message: "segments 必须按 sourceStartUs 升序；"
                        + "本段 \(current.sourceStartUs) 小于上一段 \(previous.sourceStartUs)"
                ))
                continue
            }

            if current.sourceStartUs < previous.sourceEndUs {
                errors.append(EDLValidationError(
                    code: .segmentsOverlap,
                    path: "\(path).sourceStartUs",
                    message: "本段起点 \(current.sourceStartUs) 落在上一段区间 "
                        + "[\(previous.sourceStartUs), \(previous.sourceEndUs)) 内"
                ))
            } else if current.sourceStartUs > previous.sourceEndUs {
                let gapMagnitude = UInt64(bitPattern: current.sourceStartUs &- previous.sourceEndUs)
                errors.append(EDLValidationError(
                    code: .segmentsHaveGap,
                    path: "\(path).sourceStartUs",
                    message: "本段起点 \(current.sourceStartUs) 与上一段终点 \(previous.sourceEndUs) 之间有 "
                        + "\(gapMagnitude) 微秒空洞"
                ))
            }
        }
    }

    // MARK: - zooms

    private static func checkZooms(
        _ zooms: [Zoom], segments: [Segment], sourceDurationUs: Int64, into errors: inout [EDLValidationError]
    ) {
        let keepRanges = segments.filter { $0.status == .keep }.map(\.range)

        for (index, zoom) in zooms.enumerated() {
            let path = "$.zooms[\(index)]"

            checkRange(
                startUs: zoom.sourceStartUs, endUs: zoom.sourceEndUs,
                sourceDurationUs: sourceDurationUs, path: path, into: &errors
            )

            // zoom 必须完整落在某个 keep 段内（落在 cut 段里的缩放无效）。
            let contained = keepRanges.contains { $0.contains(zoom.range) }
            if !contained {
                errors.append(EDLValidationError(
                    code: .zoomOutsideKeepSegment,
                    path: path,
                    message: "缩放区间 [\(zoom.sourceStartUs), \(zoom.sourceEndUs)) "
                        + "没有完整落在任何 status=keep 的 segment 内"
                ))
            }

            // targetPoint 范围（用 ClosedRange.contains 同时拦截 NaN）。
            let point = zoom.targetPoint
            let pointRange = SchemaLimits.targetPointMin...SchemaLimits.targetPointMax
            if !pointRange.contains(point.x) {
                errors.append(EDLValidationError(
                    code: .targetPointOutOfRange,
                    path: "\(path).targetPoint.x",
                    message: "x=\(point.x) 超出 [\(SchemaLimits.targetPointMin), \(SchemaLimits.targetPointMax)]"
                ))
            }
            if !pointRange.contains(point.y) {
                errors.append(EDLValidationError(
                    code: .targetPointOutOfRange,
                    path: "\(path).targetPoint.y",
                    message: "y=\(point.y) 超出 [\(SchemaLimits.targetPointMin), \(SchemaLimits.targetPointMax)]"
                ))
            }

            // scale 范围（用 ClosedRange.contains 同时拦截 NaN）。
            let scaleRange = SchemaLimits.scaleMin...SchemaLimits.scaleMax
            if !scaleRange.contains(zoom.scale) {
                errors.append(EDLValidationError(
                    code: .scaleOutOfRange,
                    path: "\(path).scale",
                    message: "scale=\(zoom.scale) 超出 [\(SchemaLimits.scaleMin), \(SchemaLimits.scaleMax)]"
                ))
            }
        }
    }

    // MARK: - 时间范围

    private static func checkRange(
        startUs: Int64, endUs: Int64, sourceDurationUs: Int64, path: String, into errors: inout [EDLValidationError]
    ) {
        if startUs < 0 || startUs > sourceDurationUs {
            errors.append(EDLValidationError(
                code: .timeOutOfRange,
                path: "\(path).sourceStartUs",
                message: "sourceStartUs=\(startUs) 超出 [0, \(sourceDurationUs)]"
            ))
        }
        if endUs < 0 || endUs > sourceDurationUs {
            errors.append(EDLValidationError(
                code: .timeOutOfRange,
                path: "\(path).sourceEndUs",
                message: "sourceEndUs=\(endUs) 超出 [0, \(sourceDurationUs)]"
            ))
        }
        if startUs >= endUs {
            errors.append(EDLValidationError(
                code: .startNotBeforeEnd,
                path: path,
                message: "必须满足 sourceStartUs < sourceEndUs，实际 start=\(startUs) end=\(endUs)"
            ))
        }
    }
}
