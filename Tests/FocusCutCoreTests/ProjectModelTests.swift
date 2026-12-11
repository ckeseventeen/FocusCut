import Foundation
import Testing
@testable import FocusCutCore

/// 四个模型的读写往返一致性（T-02 完成标准 1、2）。
@Suite("ProjectModelTests")
struct ProjectModelTests {

    // MARK: - 往返一致

    @Test("project.json 往返一致，覆盖全部字段")
    func projectRoundTrip() throws {
        let original = Fixtures.project()
        let data = try Fixtures.encode(original)
        let decoded = try Fixtures.decode(Project.self, from: data)
        #expect(decoded == original)

        // 逐字段确认没有被默认值悄悄吃掉。
        #expect(decoded.schemaVersion == AppConstants.schemaVersion)
        #expect(decoded.createdAt == "2026-12-11T10:00:00Z")
        #expect(decoded.state == .ready)
        #expect(decoded.canvas.width == 3840)
        #expect(decoded.canvas.height == 2160)
        #expect(decoded.canvas.fps == AppConstants.defaultFrameRate)
        #expect(decoded.style.wallpaper == "gradient_midnight")
        #expect(decoded.style.paddingPx == 64)
        #expect(decoded.style.cornerRadiusPx == 20)
        #expect(decoded.style.portraitMode == "blur_background")
        #expect(decoded.style.iosBezelEnabled == true)
        #expect(decoded.tracks.count == 4)
        #expect(decoded.sourceDurationUs == Fixtures.sourceDurationUs)
    }

    @Test("轨道可选字段 device 能正确往返")
    func trackDeviceRoundTrip() throws {
        let original = Fixtures.project()
        let decoded = try Fixtures.decode(Project.self, from: try Fixtures.encode(original))

        #expect(decoded.tracks[0].device == nil)
        #expect(decoded.tracks[1].device == "iPad Pro")
        #expect(decoded.tracks[1].type == .iosScreen)
        #expect(decoded.tracks[1].startOffsetUs == 42_000)
        #expect(decoded.tracks[2].type == .camera)
        #expect(decoded.tracks[3].type == .microphone)
    }

    @Test("timeline.json 往返一致，覆盖全部字段")
    func timelineRoundTrip() throws {
        let original = Fixtures.timeline()
        let decoded = try Fixtures.decode(Timeline.self, from: try Fixtures.encode(original))
        #expect(decoded == original)

        #expect(decoded.segments.count == 2)
        #expect(decoded.segments[0].status == .keep)
        #expect(decoded.segments[0].layout == .macWithPip)
        #expect(decoded.segments[0].audioFadeUs == 15_000)
        #expect(decoded.segments[0].reason == "核心开场讲解")
        #expect(decoded.segments[1].status == .cut)
        #expect(decoded.segments[1].layout == nil)
        #expect(decoded.segments[1].audioFadeUs == nil)
        #expect(decoded.zooms.count == 1)
        #expect(decoded.zooms[0].targetPoint == TargetPoint(x: 0.65, y: 0.32))
        #expect(decoded.zooms[0].scale == 1.8)
        #expect(decoded.zooms[0].easing == .spring)
    }

    @Test("transcript.json 往返一致，覆盖全部字段")
    func transcriptRoundTrip() throws {
        let original = Fixtures.transcript()
        let decoded = try Fixtures.decode(Transcript.self, from: try Fixtures.encode(original))
        #expect(decoded == original)

        #expect(decoded.language == "zh")
        #expect(decoded.model == "openai_whisper-large-v3")
        #expect(decoded.words.count == 2)
        #expect(decoded.words[0].text == "今天")
        #expect(decoded.words[0].confidence == 0.94)
        #expect(decoded.silences.count == 1)
        #expect(decoded.silences[0].startUs == 14_800_000)
    }

    @Test("mouse_events.jsonl 往返一致，覆盖全部事件类型")
    func mouseEventsRoundTrip() throws {
        let original = Fixtures.mouseEvents()
        let text = try MouseEventJSONL.encode(original)
        let decoded = try MouseEventJSONL.decode(text)
        #expect(decoded == original)

        #expect(decoded.count == 4)
        #expect(decoded[0].type == .move)
        #expect(decoded[1].type == .leftDown)
        #expect(decoded[2].type == .leftUp)
        #expect(decoded[3].type == .scroll)
        #expect(decoded[3].deltaY == -3)
        #expect(decoded[0].deltaY == nil)
    }

    @Test("JSONL 每行一个对象，行数与事件数一致")
    func jsonlLineCount() throws {
        let text = try MouseEventJSONL.encode(Fixtures.mouseEvents())
        let lines = text.split(separator: "\n").count
        #expect(lines == Fixtures.mouseEvents().count)
    }

    @Test("JSONL 解析遇到坏行时抛带行号的错误，不静默跳过")
    func jsonlMalformedLineThrows() {
        let text = """
        {"tUs": 1250000, "type": "move", "x": 0.4, "y": 0.6}
        {"tUs": 1302000, "type": "bogus", "x": 0.4, "y": 0.6}
        """
        #expect(throws: MouseEventJSONLError.self) {
            try MouseEventJSONL.decode(text)
        }
    }

    @Test("JSONL 跳过空行")
    func jsonlSkipsBlankLines() throws {
        let text = """
        {"tUs": 1250000, "type": "move", "x": 0.4, "y": 0.6}

        {"tUs": 1302000, "type": "left_down", "x": 0.4, "y": 0.6}
        """
        let events = try MouseEventJSONL.decode(text)
        #expect(events.count == 2)
    }

    // MARK: - 时间基准

    @Test("模型里所有 Us 字段在 JSON 里都是整数，没有浮点时间")
    func timeFieldsAreIntegers() throws {
        // 把四个模型都编码出来，递归检查：凡是以 Us 结尾的键，值必须是整数。
        let payloads: [Data] = [
            try Fixtures.encode(Fixtures.project()),
            try Fixtures.encode(Fixtures.timeline()),
            try Fixtures.encode(Fixtures.transcript()),
            try Fixtures.encode(Fixtures.mouseEvents())
        ]

        for data in payloads {
            let root = try JSONSerialization.jsonObject(with: data)
            let offenders = Self.floatTimeKeys(in: root, path: "$")
            #expect(offenders.isEmpty, "发现浮点时间字段：\(offenders)")
        }
    }

    /// 递归找出「键名以 Us 结尾但值是浮点」的路径。
    private static func floatTimeKeys(in value: Any, path: String) -> [String] {
        var found: [String] = []
        if let object = value as? [String: Any] {
            for (key, child) in object {
                let childPath = "\(path).\(key)"
                if key.hasSuffix("Us"), let number = child as? NSNumber, CFNumberIsFloatType(number) {
                    found.append(childPath)
                }
                found.append(contentsOf: floatTimeKeys(in: child, path: childPath))
            }
        } else if let array = value as? [Any] {
            for (index, child) in array.enumerated() {
                found.append(contentsOf: floatTimeKeys(in: child, path: "\(path)[\(index)]"))
            }
        }
        return found
    }

    @Test("时间字段在 Swift 侧是 Int64，不是 Double 或 TimeInterval")
    func timeFieldsAreInt64() {
        // 编译期即可保证：下面几处赋值若类型不是 Int64 会直接编译失败。
        let segment = Fixtures.timeline().segments[0]
        let start: Int64 = segment.sourceStartUs
        let end: Int64 = segment.sourceEndUs
        #expect(start == 1_250_000)
        #expect(end == 14_800_000)

        let word = Fixtures.transcript().words[0]
        let wordStart: Int64 = word.startUs
        #expect(wordStart == 1_250_000)

        let project = Fixtures.project()
        let duration: Int64 = project.sourceDurationUs
        #expect(duration == Fixtures.sourceDurationUs)
    }

    // MARK: - 推导值

    @Test("时间线时长由 keep 段推导，不落盘")
    func timelineDurationIsDerived() throws {
        let timeline = Fixtures.timeline()
        // 只有 seg_0001 是 keep：14800000 - 1250000 = 13550000
        #expect(timeline.timelineDurationUs == 13_550_000)

        // 编码后的 JSON 里不应出现任何时间线时间字段（D3）。
        let data = try Fixtures.encode(timeline)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let keys = Set(object?.keys ?? [:].keys)
        #expect(keys == ["schemaVersion", "segments", "zooms"])
    }
}
