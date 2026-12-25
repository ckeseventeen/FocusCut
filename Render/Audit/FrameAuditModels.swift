import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// OCR 识别的单个文字框（归一化左上角原点 `0...1`，供 Agent 点击/缩放定位）。
public struct OCRTextBox: Codable, Equatable, Sendable {
    public let text: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let target: TargetPoint
    public let confidence: Float

    public init(text: String, x: Double, y: Double, width: Double, height: Double, confidence: Float) {
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.target = TargetPoint(x: x + width * 0.5, y: y + height * 0.5)
        self.confidence = confidence
    }
}

/// `focuscut-cli frame` 返回结果。
public struct FrameAuditResult: Codable, Equatable, Sendable {
    public let path: String
    public let sourceUs: Int64
    public let width: Int
    public let height: Int
    public let zoomDisabled: Bool
    public let text: [OCRTextBox]?
}

/// `focuscut-cli storyboard` 返回结果。
public struct StoryboardAuditResult: Codable, Equatable, Sendable {
    public let path: String
    public let fromUs: Int64
    public let toUs: Int64
    public let frameCount: Int
    public let width: Int
    public let height: Int
}
