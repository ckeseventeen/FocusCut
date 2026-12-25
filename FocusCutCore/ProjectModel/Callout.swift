import Foundation

/// UI 高亮指引标注框样式。
public enum CalloutStyle: String, Codable, Equatable, Sendable, CaseIterable {
    /// 发光高亮框 + 顶部悬浮说明标签。
    case highlightBox = "highlight_box"
    /// 醒目标注胶囊。
    case badge
}

/// 源画面上的同步 UI 高亮标注框（归一化坐标 `0...1`，时间 `Int64` 微秒）。
///
/// 独立保存在工程包的 `data/callouts.json`，不修改 `timeline.json`（D1 / D3）。
public struct CalloutAnnotation: Codable, Equatable, Sendable, Identifiable {

    public var id: String
    public var sourceStartUs: Int64
    public var sourceEndUs: Int64
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var style: CalloutStyle
    public var text: String
    /// 十六进制强调色（默认科技亮青 `#38BDF8`）。
    public var colorHex: String

    public init(
        id: String,
        sourceStartUs: Int64,
        sourceEndUs: Int64,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        style: CalloutStyle = .highlightBox,
        text: String = "",
        colorHex: String = "#38BDF8"
    ) {
        self.id = id
        self.sourceStartUs = sourceStartUs
        self.sourceEndUs = sourceEndUs
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.style = style
        self.text = text
        self.colorHex = colorHex
    }

    public var range: TimeRange {
        TimeRange(startUs: sourceStartUs, endUs: sourceEndUs)
    }

    public var isValid: Bool {
        guard sourceStartUs >= 0, sourceStartUs < sourceEndUs else { return false }
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite else { return false }
        guard x >= 0.0, x <= 1.0, y >= 0.0, y <= 1.0 else { return false }
        guard width > 0.0, height > 0.0 else { return false }
        guard x + width <= 1.0001, y + height <= 1.0001 else { return false }
        return true
    }
}

/// `data/callouts.json` 文档包装。
public struct CalloutDocument: Codable, Equatable, Sendable {

    public var schemaVersion: Int
    public var items: [CalloutAnnotation]

    public init(
        schemaVersion: Int = AppConstants.schemaVersion,
        items: [CalloutAnnotation] = []
    ) {
        self.schemaVersion = schemaVersion
        self.items = items
    }
}
