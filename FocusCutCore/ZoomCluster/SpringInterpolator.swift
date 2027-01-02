import Foundation

/// 物理阻尼弹簧插值器（T-03）。
///
/// 使用二阶阻尼谐振子解析解在 `[0, 1]` 上求值并归一化端点：
/// - `progress <= 0` 严格返回 `0`
/// - `progress >= 1` 严格返回 `1`
/// - 默认临界阻尼（`dampingRatio = 1.0`）保证严格单调递增、无过冲（0% < 2%）。
public enum SpringInterpolator {

    private static let defaultCriticalEndVal: Double = 1.0
        - (1.0 + AppConstants.springNaturalFrequency) * exp(-AppConstants.springNaturalFrequency)

    /// 计算进度 `progress`（`0...1`）对应的弹簧输出值。
    public static func evaluate(
        progress: Double,
        dampingRatio: Double = AppConstants.springDampingRatio,
        naturalFrequency: Double = AppConstants.springNaturalFrequency
    ) -> Double {
        if progress <= 0 { return 0 }
        if progress >= 1 { return 1 }

        let omega = max(0.1, naturalFrequency)
        let zeta = max(0.1, dampingRatio)

        func raw(_ t: Double) -> Double {
            if abs(zeta - 1.0) < 1e-6 {
                return 1.0 - (1.0 + omega * t) * exp(-omega * t)
            } else if zeta < 1.0 {
                let damped = omega * sqrt(1.0 - zeta * zeta)
                let decay = exp(-zeta * omega * t)
                let trig = cos(damped * t) + (zeta / sqrt(1.0 - zeta * zeta)) * sin(damped * t)
                return 1.0 - decay * trig
            } else {
                let root = sqrt(zeta * zeta - 1.0)
                let r1 = -omega * (zeta - root)
                let r2 = -omega * (zeta + root)
                let c1 = r2 / (r2 - r1)
                let c2 = -r1 / (r2 - r1)
                return 1.0 - c1 * exp(r1 * t) - c2 * exp(r2 * t)
            }
        }

        let endVal: Double
        if abs(zeta - AppConstants.springDampingRatio) < 1e-9
            && abs(omega - AppConstants.springNaturalFrequency) < 1e-9 {
            endVal = defaultCriticalEndVal
        } else {
            endVal = raw(1.0)
        }
        guard abs(endVal) > 1e-9 else { return progress }
        return raw(progress) / endVal
    }
}

/// 实时预览与离线渲染共用的缩放状态求值器。
public struct EvaluatedZoom: Equatable, Sendable {
    public let scale: Double
    public let target: TargetPoint

    public init(scale: Double, target: TargetPoint) {
        self.scale = scale
        self.target = target
    }
}

public enum ZoomEvaluator {

    /// 计算给定源时间 `us` 处应呈现的缩放倍数与中心锚点。
    public static func evaluate(atUs us: Int64, zooms: [Zoom]) -> EvaluatedZoom {
        let resting = EvaluatedZoom(scale: AppConstants.zoomMinScale, target: TargetPoint(x: 0.5, y: 0.5))
        guard let zoom = zooms.first(where: { $0.range.contains(us) }) else {
            return resting
        }

        let totalDuration = max(1, zoom.sourceEndUs - zoom.sourceStartUs)
        let effectiveTransition = min(AppConstants.zoomTransitionUs, totalDuration / 2)
        guard effectiveTransition > 0 else {
            return EvaluatedZoom(scale: zoom.scale, target: zoom.targetPoint)
        }

        let into = us - zoom.sourceStartUs
        let outOf = zoom.sourceEndUs - us
        let edge = min(into, outOf)
        let linearProgress = min(1.0, max(0.0, Double(edge) / Double(effectiveTransition)))
        let factor = SpringInterpolator.evaluate(progress: linearProgress)

        return EvaluatedZoom(
            scale: AppConstants.zoomMinScale + (zoom.scale - AppConstants.zoomMinScale) * factor,
            target: TargetPoint(
                x: 0.5 + (zoom.targetPoint.x - 0.5) * factor,
                y: 0.5 + (zoom.targetPoint.y - 0.5) * factor
            )
        )
    }
}
