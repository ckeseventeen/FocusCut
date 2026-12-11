import Foundation

/// `timeline.json` 的模型（spec.md §6.3）——剪辑决策表，工程包的唯一事实来源。
///
/// **所有时间都是源时间（媒体时间）**，单位微秒（D3）。
/// 时间线时间由 `segments` 推导，不落盘：剪掉一段之后，其余标记不会错位。
public struct Timeline: Codable, Equatable, Sendable {

    public var schemaVersion: Int
    /// 按 `sourceStartUs` 升序、首尾相接、不重叠、不留空洞的源时间段。
    public var segments: [Segment]
    /// 自动缩放区间，必须完整落在某个 `status: keep` 的 segment 内。
    public var zooms: [Zoom]

    public init(
        schemaVersion: Int = AppConstants.schemaVersion,
        segments: [Segment] = [],
        zooms: [Zoom] = []
    ) {
        self.schemaVersion = schemaVersion
        self.segments = segments
        self.zooms = zooms
    }

    /// 时间线总时长（微秒）= 所有 `keep` 段时长之和。
    ///
    /// 这是推导值，不落盘（D3）。
    public var timelineDurationUs: Int64 {
        segments.filter { $0.status == .keep }.reduce(0) { $0 + ($1.sourceEndUs - $1.sourceStartUs) }
    }
}

/// 段的取舍状态。
public enum SegmentStatus: String, Codable, Equatable, Sendable, CaseIterable {
    case keep
    case cut
}

/// 段的画面布局。MVP 只有两种（spec.md §6.3）；
/// `split_mac_ios`、`portrait_full` 留到 v0.2。
public enum Layout: String, Codable, Equatable, Sendable, CaseIterable {
    case macWithPip = "mac_with_pip"
    case iosShowcase = "ios_showcase"
}

/// 缩放缓动曲线。spec.md §6.3 只出现 `spring`，其余取值待确认（见 tasks/handoff/T-02.md）。
public enum Easing: String, Codable, Equatable, Sendable, CaseIterable {
    case spring
}

/// 一个源时间段及其剪辑决策。
public struct Segment: Codable, Equatable, Sendable {

    public var id: String
    public var sourceStartUs: Int64
    public var sourceEndUs: Int64
    public var status: SegmentStatus
    /// 人类可读的取舍理由（AI 粗剪给出的依据）。
    public var reason: String?
    /// 画面布局。`cut` 段不需要。
    public var layout: Layout?
    /// 段首尾的音频淡化时长（微秒）。缺省时由 `AppConstants.audioCrossfadeUs` 兜底。
    public var audioFadeUs: Int64?

    public init(
        id: String,
        sourceStartUs: Int64,
        sourceEndUs: Int64,
        status: SegmentStatus,
        reason: String? = nil,
        layout: Layout? = nil,
        audioFadeUs: Int64? = nil
    ) {
        self.id = id
        self.sourceStartUs = sourceStartUs
        self.sourceEndUs = sourceEndUs
        self.status = status
        self.reason = reason
        self.layout = layout
        self.audioFadeUs = audioFadeUs
    }

    /// 本段的源时间区间。
    public var range: TimeRange {
        TimeRange(startUs: sourceStartUs, endUs: sourceEndUs)
    }
}

/// 归一化坐标点，x、y 都在 `[0.0, 1.0]`。
public struct TargetPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// 一个自动缩放区间。
public struct Zoom: Codable, Equatable, Sendable {

    public var id: String
    public var sourceStartUs: Int64
    public var sourceEndUs: Int64
    public var targetPoint: TargetPoint
    /// 缩放倍数，取值范围见 `EDLValidator` 里的 `SchemaLimits`。
    public var scale: Double
    public var easing: Easing

    public init(
        id: String,
        sourceStartUs: Int64,
        sourceEndUs: Int64,
        targetPoint: TargetPoint,
        scale: Double,
        easing: Easing = .spring
    ) {
        self.id = id
        self.sourceStartUs = sourceStartUs
        self.sourceEndUs = sourceEndUs
        self.targetPoint = targetPoint
        self.scale = scale
        self.easing = easing
    }

    /// 本缩放区间的源时间区间。
    public var range: TimeRange {
        TimeRange(startUs: sourceStartUs, endUs: sourceEndUs)
    }
}
