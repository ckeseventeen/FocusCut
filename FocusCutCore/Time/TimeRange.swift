import Foundation

/// 源时间区间，单位微秒（D2：时间一律 `Int64` 微秒，禁止浮点秒）。
///
/// 所有时间区间都指**源时间**（媒体时间），不是时间线时间（D3）。
/// 时间线时间由 `Timeline.segments` 推导，不落盘。
public struct TimeRange: Equatable, Hashable, Sendable {

    /// 区间起点（微秒，含）。
    public var startUs: Int64

    /// 区间终点（微秒，不含）。
    public var endUs: Int64

    public init(startUs: Int64, endUs: Int64) {
        self.startUs = startUs
        self.endUs = endUs
    }

    /// 时长（微秒）。区间无序时返回负值，调用方应先用 ``isOrdered`` 判断。
    public var durationUs: Int64 {
        endUs - startUs
    }

    /// 是否满足 `start < end`。
    public var isOrdered: Bool {
        startUs < endUs
    }

    /// 区间是否完整落在 `[0, upperBoundUs]` 内。
    public func isWithin(upperBoundUs: Int64) -> Bool {
        startUs >= 0 && endUs <= upperBoundUs
    }

    /// 时间点是否落在本区间内（`start ≤ t < end`）。
    ///
    /// 前置条件：本区间已 ``isOrdered``。无序区间一律返回 `false`。
    public func contains(_ us: Int64) -> Bool {
        guard isOrdered else { return false }
        return us >= startUs && us < endUs
    }

    /// 另一个区间是否完整落在本区间内。
    ///
    /// 前置条件：两个区间都已 ``isOrdered``。任一无序即返回 `false`。
    public func contains(_ other: TimeRange) -> Bool {
        guard isOrdered, other.isOrdered else { return false }
        return other.startUs >= startUs && other.endUs <= endUs
    }

    /// 两个区间是否有交集（首尾相接不算重叠）。
    ///
    /// 前置条件：两个区间都已 ``isOrdered``。任一无序即返回 `false`。
    public func overlaps(_ other: TimeRange) -> Bool {
        guard isOrdered, other.isOrdered else { return false }
        return startUs < other.endUs && other.startUs < endUs
    }

    /// 本区间终点是否正好等于 `other` 的起点（首尾相接）。
    public func isAdjacentTo(_ other: TimeRange) -> Bool {
        endUs == other.startUs
    }
}
