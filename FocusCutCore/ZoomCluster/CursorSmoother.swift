import Foundation

/// 原始或平滑后的光标采样点（归一化画布坐标 `0...1`）。
public struct CursorSample: Equatable, Sendable {
    public let tUs: Int64
    public let x: Double
    public let y: Double

    public init(tUs: Int64, x: Double, y: Double) {
        self.tUs = tUs
        self.x = x
        self.y = y
    }
}

/// 某一帧上的光标、点击波纹与快捷键叠加状态（B1 + B4）。
public struct CursorState: Equatable, Sendable {
    public let x: Double
    public let y: Double
    /// 若当前处于点击波纹周期内，返回 `0...1` 的扩散进度；否则为 `nil`。
    public let clickRippleProgress: Double?
    /// 若最近按下了快捷键，返回组合键文本（如 `⌘K`）；否则为 `nil`。
    public let activeKeystroke: String?
    /// 光标不透明度（`0...1`），启用静止淡出且长时间无动作时平滑衰减到 `0`。
    public let opacity: Double
    /// 是否存在真实鼠标指针采样点（纯键盘录屏时为 `false`，但仍可展示 `activeKeystroke`）。
    public let hasPointer: Bool

    public init(
        x: Double,
        y: Double,
        clickRippleProgress: Double?,
        activeKeystroke: String?,
        opacity: Double = 1.0,
        hasPointer: Bool = true
    ) {
        self.x = x
        self.y = y
        self.clickRippleProgress = clickRippleProgress
        self.activeKeystroke = activeKeystroke
        self.opacity = opacity
        self.hasPointer = hasPointer
    }
}

/// 贝塞尔光标轨迹平滑与实时状态求值（T-03 / B1 / B4）。
public enum CursorSmoother {

    /// 对原始光标采样路径执行 Catmull-Rom / 三次平滑，并将每点偏离严格钳制在 `maxDeviation` 内。
    ///
    /// - Parameters:
    ///   - samples: 原始按时间排序的采样点。
    ///   - maxDeviation: 最大允许偏离（默认 `AppConstants.cursorMaxDeviation = 0.01`，即 1% 画布宽度）。
    /// - Returns: 与原始采样点一一对应且最大欧氏偏离 `≤ maxDeviation` 的平滑采样点。
    public static func smoothPath(
        _ samples: [CursorSample],
        maxDeviation: Double = AppConstants.cursorMaxDeviation
    ) -> [CursorSample] {
        guard samples.count >= 3 else { return samples }

        let limit = max(0, maxDeviation)
        var result: [CursorSample] = []
        result.reserveCapacity(samples.count)

        for index in samples.indices {
            let origin = samples[index]
            if index == 0 || index == samples.count - 1 {
                result.append(origin)
                continue
            }

            let p0 = samples[max(0, index - 2)]
            let p1 = samples[index - 1]
            let p2 = origin
            let p3 = samples[index + 1]
            let p4 = samples[min(samples.count - 1, index + 2)]

            // 5 点二次高斯加权 + Catmull-Rom 中点混合，抑制高频手抖同时保留拐角趋势。
            let midX = (p1.x + p3.x) * 0.5 - ((p0.x - p1.x) + (p4.x - p3.x)) * 0.0625
            let midY = (p1.y + p3.y) * 0.5 - ((p0.y - p1.y) + (p4.y - p3.y)) * 0.0625
            var sx = p2.x * 0.55 + midX * 0.45
            var sy = p2.y * 0.55 + midY * 0.45

            // 严格钳制最大偏离，保证平滑后的光标路径不会漂出允许误差球（≤ 1%）。
            let dx = sx - origin.x
            let dy = sy - origin.y
            let dist = hypot(dx, dy)
            if dist > limit && dist > 0 {
                let ratio = limit / dist
                sx = origin.x + dx * ratio
                sy = origin.y + dy * ratio
            }

            sx = min(max(0.0, sx), 1.0)
            sy = min(max(0.0, sy), 1.0)
            result.append(CursorSample(tUs: origin.tUs, x: sx, y: sy))
        }

        return result
    }

    /// 从原始 `MouseEvent` 提取光标轨迹样本并平滑。
    public static func smoothedSamples(from events: [MouseEvent]) -> [CursorSample] {
        let raw = events
            .filter { $0.type == .move || $0.type == .leftDown || $0.type == .leftUp || $0.type == .scroll }
            .sorted { $0.tUs < $1.tUs }
            .map { CursorSample(tUs: $0.tUs, x: $0.x, y: $0.y) }
        return smoothPath(raw)
    }

    /// 计算给定源时间 `us` 处的平滑光标位置、点击波纹、快捷键文本与静止淡出不透明度。
    public static func state(
        atUs us: Int64,
        events: [MouseEvent],
        precomputedSamples: [CursorSample]? = nil,
        idleFadeEnabled: Bool = false
    ) -> CursorState? {
        // 点击波纹：查找距离当前时间最近、位于 [tClick, tClick + cursorClickRippleDurationUs] 的 leftDown。
        var ripple: Double?
        var latestClickTime: Int64 = -1
        for event in events where event.type == .leftDown {
            let elapsed = us - event.tUs
            if elapsed >= 0 && elapsed <= AppConstants.cursorClickRippleDurationUs,
               event.tUs >= latestClickTime {
                latestClickTime = event.tUs
                ripple = Double(elapsed) / Double(AppConstants.cursorClickRippleDurationUs)
            }
        }

        // 快捷键叠加：查找最近 keystrokeDisplayDurationUs 内的 keyDown。
        var keystroke: String?
        var latestKeyTime: Int64 = -1
        for event in events where event.type == .keyDown {
            let elapsed = us - event.tUs
            if elapsed >= 0 && elapsed <= AppConstants.keystrokeDisplayDurationUs,
               event.tUs >= latestKeyTime,
               let combo = event.keyCombo, !combo.isEmpty {
                latestKeyTime = event.tUs
                keystroke = combo
            }
        }

        let samples = precomputedSamples ?? smoothedSamples(from: events)
        guard !samples.isEmpty else {
            guard keystroke != nil || ripple != nil else { return nil }
            return CursorState(
                x: 0.5,
                y: 0.5,
                clickRippleProgress: ripple,
                activeKeystroke: keystroke,
                opacity: 0.0,
                hasPointer: false
            )
        }

        let (cx, cy) = interpolatePosition(atUs: us, samples: samples)
        let opacity = idleFadeEnabled
            ? computeIdleOpacity(atUs: us, events: events, samples: samples)
            : 1.0

        return CursorState(
            x: cx,
            y: cy,
            clickRippleProgress: ripple,
            activeKeystroke: keystroke,
            opacity: opacity,
            hasPointer: true
        )
    }

    private static func computeIdleOpacity(
        atUs us: Int64,
        events: [MouseEvent],
        samples: [CursorSample]
    ) -> Double {
        var lastActiveUs = samples[0].tUs
        var lastMovedSample = samples[0]

        for sample in samples where sample.tUs <= us {
            if hypot(sample.x - lastMovedSample.x, sample.y - lastMovedSample.y) >= 0.003 {
                lastActiveUs = max(lastActiveUs, sample.tUs)
                lastMovedSample = sample
            }
        }
        for event in events where event.tUs <= us {
            switch event.type {
            case .leftDown, .leftUp, .scroll:
                lastActiveUs = max(lastActiveUs, event.tUs)
            case .move, .keyDown, .zoomBookmark:
                continue
            }
        }

        let idleElapsed = us - lastActiveUs
        guard idleElapsed > AppConstants.cursorIdleFadeDelayUs else { return 1.0 }
        let fadeDuration = max(1, AppConstants.cursorIdleFadeDurationUs)
        let ramp = Double(idleElapsed - AppConstants.cursorIdleFadeDelayUs) / Double(fadeDuration)
        return max(0.0, min(1.0, 1.0 - ramp))
    }

    private static func interpolatePosition(atUs us: Int64, samples: [CursorSample]) -> (Double, Double) {
        if us <= samples[0].tUs {
            return (samples[0].x, samples[0].y)
        }
        if let last = samples.last, us >= last.tUs {
            return (last.x, last.y)
        }

        // 二分查找首个 tUs > us 的下标。
        var low = 0
        var high = samples.count - 1
        while low < high {
            let mid = low + (high - low) / 2
            if samples[mid].tUs <= us {
                low = mid + 1
            } else {
                high = mid
            }
        }

        let next = samples[low]
        let prev = samples[max(0, low - 1)]
        let span = next.tUs - prev.tUs
        guard span > 0 else { return (next.x, next.y) }

        let t = Double(us - prev.tUs) / Double(span)
        return (
            prev.x + (next.x - prev.x) * t,
            prev.y + (next.y - prev.y) * t
        )
    }
}
