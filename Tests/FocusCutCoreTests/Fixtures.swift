import Foundation
@testable import FocusCutCore

/// 测试共用的样本数据。
///
/// 所有时间都是 `Int64` 微秒；所有取值都来自 `AppConstants` 或 spec.md 的示例。
enum Fixtures {

    /// 一个覆盖全部字段的合法工程。
    static func project() -> Project {
        Project(
            schemaVersion: AppConstants.schemaVersion,
            createdAt: "2026-12-11T10:00:00Z",
            state: .ready,
            canvas: Canvas(width: 3840, height: 2160, fps: AppConstants.defaultFrameRate),
            style: Style(
                wallpaper: "gradient_midnight",
                paddingPx: 64,
                cornerRadiusPx: 20,
                portraitMode: "blur_background",
                iosBezelEnabled: true
            ),
            tracks: [
                Track(id: "t_mac", type: .macScreen, file: "media/mac_screen.mov", startOffsetUs: 0),
                Track(
                    id: "t_ios", type: .iosScreen, device: "iPad Pro",
                    file: "media/ios_screen.mov", startOffsetUs: 42_000
                ),
                Track(
                    id: "t_cam", type: .camera, device: "iPhone 16 Pro (Continuity)",
                    file: "media/camera.mov", startOffsetUs: 18_000
                ),
                Track(
                    id: "t_mic", type: .microphone, device: "Shure MV7",
                    file: "media/mic.wav", startOffsetUs: 0
                )
            ],
            sourceDurationUs: 1_265_400_000
        )
    }

    /// 一个覆盖全部字段的合法 EDL（取自 spec.md §6.3 的示例）。
    static func timeline() -> Timeline {
        Timeline(
            schemaVersion: AppConstants.schemaVersion,
            segments: [
                Segment(
                    id: "seg_0001",
                    sourceStartUs: 1_250_000,
                    sourceEndUs: 14_800_000,
                    status: .keep,
                    reason: "核心开场讲解",
                    layout: .macWithPip,
                    audioFadeUs: 15_000
                ),
                Segment(
                    id: "seg_0002",
                    sourceStartUs: 14_800_000,
                    sourceEndUs: 18_400_000,
                    status: .cut,
                    reason: "口误重说 + 1.2s 静音气口"
                )
            ],
            zooms: [
                Zoom(
                    id: "zoom_0001",
                    sourceStartUs: 4_200_000,
                    sourceEndUs: 8_500_000,
                    targetPoint: TargetPoint(x: 0.65, y: 0.32),
                    scale: 1.8,
                    easing: .spring
                )
            ]
        )
    }

    /// 合法 EDL 对应的源素材时长（比最后一个 segment 的终点长，符合 spec 示例）。
    static let sourceDurationUs: Int64 = 1_265_400_000

    /// 覆盖全部字段的文稿。
    static func transcript() -> Transcript {
        Transcript(
            schemaVersion: AppConstants.schemaVersion,
            language: "zh",
            model: "openai_whisper-large-v3",
            words: [
                Word(text: "今天", startUs: 1_250_000, endUs: 1_520_000, confidence: 0.94),
                Word(text: "我们", startUs: 1_520_000, endUs: 1_800_000, confidence: 0.88)
            ],
            silences: [
                Silence(startUs: 14_800_000, endUs: 16_000_000)
            ]
        )
    }

    /// 覆盖全部事件类型的鼠标事件序列。
    static func mouseEvents() -> [MouseEvent] {
        [
            MouseEvent(tUs: 1_250_000, type: .move, x: 0.412, y: 0.633),
            MouseEvent(tUs: 1_302_000, type: .leftDown, x: 0.412, y: 0.633),
            MouseEvent(tUs: 1_348_000, type: .leftUp, x: 0.415, y: 0.631),
            MouseEvent(tUs: 1_400_000, type: .scroll, x: 0.415, y: 0.631, deltaY: -3)
        ]
    }

    /// 把对象编码成 JSON Data。
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    /// 解码 JSON Data。
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    /// 用 JSON 文本构造 `timeline.json` 的 Data，供校验器测试用。
    static func timelineJSON(_ text: String) -> Data {
        Data(text.utf8)
    }

    /// 合法 EDL 的 JSON 文本（与 ``timeline()`` 等价），供需要改写某个字段的测试做基线。
    static let validTimelineJSON = """
    {
      "schemaVersion": 1,
      "segments": [
        {
          "id": "seg_0001",
          "sourceStartUs": 1250000,
          "sourceEndUs": 14800000,
          "status": "keep",
          "reason": "核心开场讲解",
          "layout": "mac_with_pip",
          "audioFadeUs": 15000
        },
        {
          "id": "seg_0002",
          "sourceStartUs": 14800000,
          "sourceEndUs": 18400000,
          "status": "cut",
          "reason": "口误重说 + 1.2s 静音气口"
        }
      ],
      "zooms": [
        {
          "id": "zoom_0001",
          "sourceStartUs": 4200000,
          "sourceEndUs": 8500000,
          "targetPoint": { "x": 0.65, "y": 0.32 },
          "scale": 1.8,
          "easing": "spring"
        }
      ]
    }
    """
}
