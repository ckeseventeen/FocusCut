import Foundation

/// 隐私区域打码样式。
public enum RedactionStyle: String, Codable, Equatable, Sendable, CaseIterable {
    case mosaic
    case blur
    case solid
}

/// 源画面上的隐私打码区域（归一化坐标 `0...1`，左上角原点，时间一律 `Int64` 微秒）。
///
/// 独立保存在工程包的 `data/redactions.json`，不修改 `timeline.json` 格式（D1 / D3）。
public struct RedactionRegion: Codable, Equatable, Sendable, Identifiable {

    public var id: String
    public var sourceStartUs: Int64
    public var sourceEndUs: Int64
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var style: RedactionStyle
    public var label: String?

    public init(
        id: String,
        sourceStartUs: Int64,
        sourceEndUs: Int64,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        style: RedactionStyle = .mosaic,
        label: String? = nil
    ) {
        self.id = id
        self.sourceStartUs = sourceStartUs
        self.sourceEndUs = sourceEndUs
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.style = style
        self.label = label
    }

    public var range: TimeRange {
        TimeRange(startUs: sourceStartUs, endUs: sourceEndUs)
    }

    /// 校验时间和归一化矩形边界（拦截 NaN / Inf / 越界）。
    public var isValid: Bool {
        guard sourceStartUs >= 0, sourceStartUs < sourceEndUs else { return false }
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite else { return false }
        guard x >= 0.0, x <= 1.0, y >= 0.0, y <= 1.0 else { return false }
        guard width > 0.0, height > 0.0 else { return false }
        guard x + width <= 1.0001, y + height <= 1.0001 else { return false }
        return true
    }
}

/// `data/redactions.json` 文档包装。
public struct RedactionDocument: Codable, Equatable, Sendable {

    public var schemaVersion: Int
    public var regions: [RedactionRegion]

    public init(
        schemaVersion: Int = AppConstants.schemaVersion,
        regions: [RedactionRegion] = []
    ) {
        self.schemaVersion = schemaVersion
        self.regions = regions
    }
}
