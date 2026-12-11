import Foundation
import CryptoKit
import Testing
@testable import FocusCutCore

/// EDL 校验器测试（T-02 完成标准 3–7）。
///
/// spec.md §6.3 的每一条约束各有一个测试；非法 EDL 落盘场景用 SHA-256 断言原文件字节不变。
@Suite("EDLValidatorTests")
struct EDLValidatorTests {

    // MARK: - 合法 EDL

    @Test("合法 EDL 通过校验，返回空错误列表")
    func validTimelinePasses() {
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(Fixtures.validTimelineJSON),
            sourceDurationUs: Fixtures.sourceDurationUs
        )
        #expect(result.isValid)
        #expect(result.errors.isEmpty)
    }

    @Test("已解码的合法 Timeline 通过校验")
    func validDecodedTimelinePasses() {
        let result = EDLValidator.validate(
            timeline: Fixtures.timeline(),
            sourceDurationUs: Fixtures.sourceDurationUs
        )
        #expect(result.isValid)
    }

    @Test("空 segments 与空 zooms 也是合法 EDL")
    func emptyTimelinePasses() {
        let json = #"{"schemaVersion": 1, "segments": [], "zooms": []}"#
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: Fixtures.sourceDurationUs
        )
        #expect(result.isValid)
    }

    // MARK: - 时间范围

    @Test("范围越界：sourceEndUs 超出 sourceDurationUs")
    func timeOutOfRange() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 0, "sourceEndUs": 9999999999, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(!result.isValid)
        #expect(result.codes.contains(.timeOutOfRange))
        #expect(result.errors.contains { $0.path == "$.segments[0].sourceEndUs" })
    }

    @Test("范围越界：负的 sourceStartUs")
    func negativeStart() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": -1000, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.timeOutOfRange))
        #expect(result.errors.contains { $0.path == "$.segments[0].sourceStartUs" })
    }

    @Test("start >= end 被拒绝")
    func startNotBeforeEnd() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 5000, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.startNotBeforeEnd))
    }

    @Test("start > end 同样被拒绝")
    func startAfterEnd() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 9000, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.startNotBeforeEnd))
    }

    // MARK: - segments 顺序与衔接

    @Test("segments 非升序被拒绝")
    func segmentsNotAscending() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 5000, "sourceEndUs": 8000, "status": "keep"},
            {"id": "s2", "sourceStartUs": 1000, "sourceEndUs": 4000, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.segmentsNotAscending))
        #expect(result.errors.contains { $0.path == "$.segments[1].sourceStartUs" })
    }

    @Test("segments 重叠被拒绝")
    func segmentsOverlap() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"},
            {"id": "s2", "sourceStartUs": 3000, "sourceEndUs": 8000, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.segmentsOverlap))
    }

    @Test("segments 有空洞被拒绝")
    func segmentsHaveGap() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"},
            {"id": "s2", "sourceStartUs": 6000, "sourceEndUs": 9000, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.segmentsHaveGap))
        #expect(result.errors.contains { $0.message.contains("1000 微秒空洞") })
    }

    @Test("首尾相接的 segments 合法")
    func adjacentSegmentsPass() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"},
            {"id": "s2", "sourceStartUs": 5000, "sourceEndUs": 9000, "status": "cut"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.isValid)
    }

    // MARK: - zoom 归属

    @Test("zoom 落在 cut 段内被拒绝")
    func zoomInsideCutSegment() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"},
            {"id": "s2", "sourceStartUs": 5000, "sourceEndUs": 9000, "status": "cut"}
          ],
          "zooms": [
            {
              "id": "z1", "sourceStartUs": 6000, "sourceEndUs": 7000,
              "targetPoint": {"x": 0.5, "y": 0.5}, "scale": 1.5, "easing": "spring"
            }
          ]
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.zoomOutsideKeepSegment))
    }

    @Test("zoom 跨越 keep 段边界被拒绝")
    func zoomStraddlesKeepBoundary() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"},
            {"id": "s2", "sourceStartUs": 5000, "sourceEndUs": 9000, "status": "keep"}
          ],
          "zooms": [
            {
              "id": "z1", "sourceStartUs": 4000, "sourceEndUs": 6000,
              "targetPoint": {"x": 0.5, "y": 0.5}, "scale": 1.5, "easing": "spring"
            }
          ]
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.zoomOutsideKeepSegment))
    }

    @Test("zoom 完整落在 keep 段内合法")
    func zoomInsideKeepSegmentPasses() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": [
            {
              "id": "z1", "sourceStartUs": 2000, "sourceEndUs": 3000,
              "targetPoint": {"x": 0.5, "y": 0.5}, "scale": 1.5, "easing": "spring"
            }
          ]
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.isValid)
    }

    // MARK: - 缩放参数范围

    @Test("targetPoint.x 越界被拒绝")
    func targetPointXOutOfRange() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": [
            {
              "id": "z1", "sourceStartUs": 2000, "sourceEndUs": 3000,
              "targetPoint": {"x": 1.5, "y": 0.5}, "scale": 1.5, "easing": "spring"
            }
          ]
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.targetPointOutOfRange))
        #expect(result.errors.contains { $0.path == "$.zooms[0].targetPoint.x" })
    }

    @Test("targetPoint.y 越界被拒绝")
    func targetPointYOutOfRange() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": [
            {
              "id": "z1", "sourceStartUs": 2000, "sourceEndUs": 3000,
              "targetPoint": {"x": 0.5, "y": -0.2}, "scale": 1.5, "easing": "spring"
            }
          ]
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.targetPointOutOfRange))
        #expect(result.errors.contains { $0.path == "$.zooms[0].targetPoint.y" })
    }

    @Test("scale 越界被拒绝")
    func scaleOutOfRange() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": [
            {
              "id": "z1", "sourceStartUs": 2000, "sourceEndUs": 3000,
              "targetPoint": {"x": 0.5, "y": 0.5}, "scale": 5.0, "easing": "spring"
            }
          ]
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.scaleOutOfRange))
        #expect(result.errors.contains { $0.path == "$.zooms[0].scale" })
    }

    @Test("scale 低于下限被拒绝")
    func scaleBelowMinimum() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": [
            {
              "id": "z1", "sourceStartUs": 2000, "sourceEndUs": 3000,
              "targetPoint": {"x": 0.5, "y": 0.5}, "scale": 0.5, "easing": "spring"
            }
          ]
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.scaleOutOfRange))
    }

    // MARK: - 枚举取值

    @Test("status 取值非法被拒绝")
    func invalidStatus() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "maybe"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.invalidEnumValue))
        #expect(result.errors.contains { $0.path == "$.segments[0].status" })
    }

    @Test("layout 取值非法被拒绝（含 v0.2 才有的取值）")
    func invalidLayout() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {
              "id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000,
              "status": "keep", "layout": "split_mac_ios"
            }
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.invalidEnumValue))
        #expect(result.errors.contains { $0.path == "$.segments[0].layout" })
    }

    @Test("easing 取值非法被拒绝")
    func invalidEasing() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": [
            {
              "id": "z1", "sourceStartUs": 2000, "sourceEndUs": 3000,
              "targetPoint": {"x": 0.5, "y": 0.5}, "scale": 1.5, "easing": "bounce"
            }
          ]
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.invalidEnumValue))
        #expect(result.errors.contains { $0.path == "$.zooms[0].easing" })
    }

    // MARK: - 结构层

    @Test("缺少必填字段被拒绝")
    func missingField() {
        let json = #"{"schemaVersion": 1, "segments": []}"#
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.missingField))
        #expect(result.errors.contains { $0.path == "$.zooms" })
    }

    @Test("引用不存在的字段：出现 spec 未定义的键被拒绝")
    func unknownField() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {
              "id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000,
              "status": "keep", "timelineStartUs": 0
            }
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.unknownField))
        #expect(result.errors.contains { $0.path == "$.segments[0].timelineStartUs" })
    }

    @Test("浮点时间被拒绝（D2）")
    func floatTimeRejected() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000.0, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.typeMismatch))
        #expect(result.errors.contains { $0.path == "$.segments[0].sourceStartUs" })
    }

    @Test("时间字段传字符串被拒绝")
    func stringTimeRejected() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": "1000", "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.typeMismatch))
    }

    @Test("非法 JSON 被拒绝")
    func malformedJSON() {
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON("{ not json"),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.malformedJSON))
    }

    @Test("顶层不是对象被拒绝")
    func rootNotObject() {
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON("[1, 2, 3]"),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.malformedJSON))
    }

    @Test("未知 schemaVersion 被拒绝，不按当前格式硬解")
    func unsupportedSchemaVersion() {
        let json = #"{"schemaVersion": 2, "segments": [], "zooms": []}"#
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.unsupportedSchemaVersion))
    }

    // MARK: - 错误输出结构

    @Test("错误输出是结构化的：错误码 + JSON 路径 + 人类可读说明")
    func errorsAreStructured() {
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 5000, "sourceEndUs": 5000, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(!result.errors.isEmpty)

        for error in result.errors {
            #expect(!error.code.rawValue.isEmpty)
            #expect(!error.path.isEmpty)
            #expect(!error.message.isEmpty)
            #expect(error.path.hasPrefix("$"))
        }

        // 错误本身可以编码成 JSON，供 CLI 输出结构化结果。
        let data = try? JSONEncoder().encode(result)
        #expect(data != nil)
    }

    @Test("语义层一次收齐全部错误，不是遇错即停")
    func semanticLayerCollectsAllErrors() {
        // 同时含：空洞 + scale 越界 + targetPoint 越界。
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"},
            {"id": "s2", "sourceStartUs": 6000, "sourceEndUs": 9000, "status": "keep"}
          ],
          "zooms": [
            {
              "id": "z1", "sourceStartUs": 2000, "sourceEndUs": 3000,
              "targetPoint": {"x": 1.5, "y": 0.5}, "scale": 9.0, "easing": "spring"
            }
          ]
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.segmentsHaveGap))
        #expect(result.codes.contains(.scaleOutOfRange))
        #expect(result.codes.contains(.targetPointOutOfRange))
        #expect(result.errors.count >= 3)
    }

    @Test("结构层一次收齐全部错误，不是遇错即停")
    func structureLayerCollectsAllErrors() {
        // 同时含：status 非法 + layout 非法 + 未知字段。
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {
              "id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000,
              "status": "maybe", "layout": "split_mac_ios", "timelineStartUs": 0
            }
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.invalidEnumValue))
        #expect(result.codes.contains(.unknownField))
        #expect(result.errors.count >= 3)
    }

    @Test("结构层有错时不跑语义层，避免给出误导性错误")
    func semanticLayerSkippedWhenStructureBroken() {
        // status 非法（结构层）+ 空洞（语义层）：只应报结构层错误。
        let json = """
        {
          "schemaVersion": 1,
          "segments": [
            {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "maybe"},
            {"id": "s2", "sourceStartUs": 6000, "sourceEndUs": 9000, "status": "keep"}
          ],
          "zooms": []
        }
        """
        let result = EDLValidator.validate(
            data: Fixtures.timelineJSON(json),
            sourceDurationUs: 1_000_000
        )
        #expect(result.codes.contains(.invalidEnumValue))
        #expect(!result.codes.contains(.segmentsHaveGap))
    }

    // MARK: - 校验不落盘

    @Test("4 类非法 EDL 全部被拒绝，且磁盘原文件字节不变（SHA-256）")
    func invalidEDLNeverTouchesDisk() throws {
        let cases: [(name: String, json: String)] = [
            ("越界", """
            {
              "schemaVersion": 1,
              "segments": [
                {"id": "s1", "sourceStartUs": 0, "sourceEndUs": 9999999999, "status": "keep"}
              ],
              "zooms": []
            }
            """),
            ("重叠", """
            {
              "schemaVersion": 1,
              "segments": [
                {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"},
                {"id": "s2", "sourceStartUs": 3000, "sourceEndUs": 8000, "status": "keep"}
              ],
              "zooms": []
            }
            """),
            ("zoom 落在 cut 段", """
            {
              "schemaVersion": 1,
              "segments": [
                {"id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000, "status": "keep"},
                {"id": "s2", "sourceStartUs": 5000, "sourceEndUs": 9000, "status": "cut"}
              ],
              "zooms": [
                {
                  "id": "z1", "sourceStartUs": 6000, "sourceEndUs": 7000,
                  "targetPoint": {"x": 0.5, "y": 0.5}, "scale": 1.5, "easing": "spring"
                }
              ]
            }
            """),
            ("layout 取值非法", """
            {
              "schemaVersion": 1,
              "segments": [
                {
                  "id": "s1", "sourceStartUs": 1000, "sourceEndUs": 5000,
                  "status": "keep", "layout": "portrait_full"
                }
              ],
              "zooms": []
            }
            """)
        ]

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-validator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for (name, json) in cases {
            let file = directory.appendingPathComponent("\(name).json")
            let data = Data(json.utf8)
            try data.write(to: file)

            let before = try Data(contentsOf: file)
            let digestBefore = SHA256.hash(data: before)

            let result = EDLValidator.validate(data: before, sourceDurationUs: 1_000_000)
            #expect(!result.isValid, "「\(name)」应该被拒绝")

            let after = try Data(contentsOf: file)
            let digestAfter = SHA256.hash(data: after)
            #expect(digestBefore == digestAfter, "「\(name)」校验后磁盘字节发生了变化")
            #expect(before == after)
        }
    }
}
