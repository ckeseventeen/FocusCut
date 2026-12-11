import Foundation
import Testing
@testable import FocusCutCore

/// EDL 校验器结构层测试：字段缺失、未知键、类型不符、枚举取值、schemaVersion。
///
/// 结构层有错时语义层不运行（见 EDLValidatorContractTests）。
@Suite("EDLValidator 结构层")
struct EDLValidatorStructureTests {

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
}
