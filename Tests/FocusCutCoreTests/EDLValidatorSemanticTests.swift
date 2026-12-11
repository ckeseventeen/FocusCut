import Foundation
import Testing
@testable import FocusCutCore

/// EDL 校验器语义层测试：时间范围、segments 衔接、zoom 归属、缩放参数范围。
///
/// spec.md §6.3 的语义约束各有一个测试。结构层（字段、类型、枚举取值）见 EDLValidatorStructureTests。
@Suite("EDLValidator 语义层")
struct EDLValidatorSemanticTests {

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
}
