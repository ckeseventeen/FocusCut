import Foundation

/// 帧号与微秒之间的整数换算。
///
/// 采集和导出两端都要在「帧序号」和「微秒时间」之间来回换算。
/// 这里一律用整数运算：浮点换算会在长素材上累积误差，导致音画对不齐（D2）。
public struct FrameClock: Equatable, Sendable {

    /// 帧率（fps）。取值来自 `AppConstants.defaultFrameRate` 或工程包的 `canvas.fps`。
    public let fps: Int

    public init(fps: Int) {
        precondition(fps > 0, "帧率必须大于 0")
        self.fps = fps
    }

    /// 一帧的时长（微秒，向下取整）。
    ///
    /// 例如 60fps → 16666 微秒。注意这是截断值，精确换算请用 ``us(forFrame:)``。
    public var frameDurationUs: Int64 {
        1_000_000 / Int64(fps)
    }

    /// 帧号 → 该帧起点的微秒时间（正帧号向上取整，保证 `frameIndex(forUs: us(forFrame: n)) == n` 且 `snapToFrame` 幂等）。
    public func us(forFrame frame: Int) -> Int64 {
        guard frame > 0 else {
            return Int64(frame) * 1_000_000 / Int64(fps)
        }
        return (Int64(frame) * 1_000_000 + Int64(fps) - 1) / Int64(fps)
    }

    /// 微秒时间 → 所在帧的帧号（向下取整）。
    public func frameIndex(forUs us: Int64) -> Int {
        guard us > 0 else { return 0 }
        return Int(us * Int64(fps) / 1_000_000)
    }

    /// 一段时长包含的完整帧数（向下取整）。
    public func frameCount(durationUs: Int64) -> Int {
        guard durationUs > 0 else { return 0 }
        return Int(durationUs * Int64(fps) / 1_000_000)
    }

    /// 把微秒时间向下吸附到所在帧的起始边界。
    public func snapToFrame(_ us: Int64) -> Int64 {
        self.us(forFrame: frameIndex(forUs: us))
    }
}
