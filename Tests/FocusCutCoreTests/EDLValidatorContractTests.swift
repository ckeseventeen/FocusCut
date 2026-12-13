import Foundation
import CryptoKit
import Testing
@testable import FocusCutCore

/// EDL 校验器的对外契约：错误输出结构、一次收齐全部错误、校验不落盘。
@Suite("EDLValidator 契约")
struct EDLValidatorContractTests {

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

    @Test("直接校验 Timeline 对象时，未知 schemaVersion、负 audioFadeUs、NaN 全部被拒绝")
    func directTimelineValidationGuards() {
        let timeline = Timeline(
            schemaVersion: AppConstants.schemaVersion + 1,
            segments: [
                Segment(
                    id: "s1",
                    sourceStartUs: 0,
                    sourceEndUs: 5_000,
                    status: .keep,
                    audioFadeUs: -100
                )
            ],
            zooms: [
                Zoom(
                    id: "z1",
                    sourceStartUs: 1_000,
                    sourceEndUs: 2_000,
                    targetPoint: TargetPoint(x: .nan, y: 0.5),
                    scale: .nan
                )
            ]
        )

        let result = EDLValidator.validate(timeline: timeline, sourceDurationUs: 10_000)
        #expect(result.codes.contains(.unsupportedSchemaVersion))
        #expect(result.codes.contains(.timeOutOfRange))
        #expect(result.codes.contains(.targetPointOutOfRange))
        #expect(result.codes.contains(.scaleOutOfRange))
    }
}
