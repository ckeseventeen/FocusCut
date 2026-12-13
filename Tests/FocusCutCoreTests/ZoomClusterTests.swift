import Foundation
import Testing
@testable import FocusCutCore

/// 缩放聚类、弹簧插值、贝塞尔光标平滑与状态求值测试（T-03 标准 4-6）。
@Suite("ZoomClusterTests")
struct ZoomClusterTests {

    @Test("T-03.4: 合成鼠标事件生成精确数量、起止、目标点和缩放倍数的区间")
    func zoomClusteringMatchesExpected() {
        let events: [MouseEvent] = [
            // 第一簇：200ms 内相邻近点击，质心 (0.20, 0.30)
            MouseEvent(tUs: 2_000_000, type: .leftDown, x: 0.19, y: 0.29),
            MouseEvent(tUs: 2_200_000, type: .leftDown, x: 0.21, y: 0.31),
            // 间隔 3.8s（远大于 zoomMinGapUs），远距离点击 → 第二簇
            MouseEvent(tUs: 6_000_000, type: .leftDown, x: 0.80, y: 0.70)
        ]

        let zooms = ZoomClusterer.generateZooms(
            from: events,
            sourceDurationUs: 10_000_000
        )

        #expect(zooms.count == 2)
        if zooms.count == 2 {
            #expect(zooms[0].sourceStartUs == 2_000_000 - AppConstants.zoomTransitionUs)
            #expect(zooms[0].sourceEndUs == 2_200_000 + AppConstants.zoomHoldPaddingUs)
            #expect(abs(zooms[0].targetPoint.x - 0.20) < 1e-6)
            #expect(abs(zooms[0].targetPoint.y - 0.30) < 1e-6)
            #expect(zooms[0].scale == AppConstants.zoomDefaultScale)

            #expect(zooms[1].sourceStartUs == 6_000_000 - AppConstants.zoomTransitionUs)
            #expect(zooms[1].sourceEndUs == 6_000_000 + AppConstants.zoomHoldPaddingUs)
            #expect(abs(zooms[1].targetPoint.x - 0.80) < 1e-6)
            #expect(abs(zooms[1].targetPoint.y - 0.70) < 1e-6)
        }
    }

    @Test("相邻近缩放自动合并，且遵循 keep 段边界通过 EDLValidator")
    func zoomMergesCloseIntervalsAndClipsToKeep() {
        let events: [MouseEvent] = [
            MouseEvent(tUs: 1_000_000, type: .leftDown, x: 0.2, y: 0.2),
            // 仅隔 1.1s，第一段结束 1.6s，第二段起 1.85s（间隔 250ms < 800ms），应合并
            MouseEvent(tUs: 2_300_000, type: .leftDown, x: 0.8, y: 0.8),
            // 快捷键主动打点缩放
            MouseEvent(tUs: 7_000_000, type: .zoomBookmark, x: 0.5, y: 0.5)
        ]

        let segments = [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 5_000_000, status: .keep, layout: .macWithPip),
            Segment(id: "s2", sourceStartUs: 5_000_000, sourceEndUs: 6_000_000, status: .cut),
            Segment(id: "s3", sourceStartUs: 6_000_000, sourceEndUs: 10_000_000, status: .keep, layout: .macWithPip)
        ]
        let keepRanges = segments.filter { $0.status == .keep }.map(\.range)
        let zooms = ZoomClusterer.generateZooms(
            from: events,
            sourceDurationUs: 10_000_000,
            keepRanges: keepRanges
        )

        #expect(zooms.count == 2)
        let timeline = Timeline(segments: segments, zooms: zooms)
        let validation = EDLValidator.validate(timeline: timeline, sourceDurationUs: 10_000_000)
        #expect(validation.isValid)
    }

    @Test("T-03.5: 弹簧插值在 [0, 1] 上单调递增，终点等于 1，过冲 ≤ 2%")
    func springInterpolatorProperties() {
        #expect(SpringInterpolator.evaluate(progress: 0) == 0)
        #expect(SpringInterpolator.evaluate(progress: 1) == 1)

        var previous = 0.0
        var maxVal = 0.0
        for step in 1...200 {
            let progress = Double(step) / 200.0
            let value = SpringInterpolator.evaluate(progress: progress)
            #expect(value >= previous - 1e-12, "在 progress=\(progress) 处非单调递增")
            #expect(value <= 1.02, "过冲超过 2%：\(value)")
            previous = value
            maxVal = max(maxVal, value)
        }
        #expect(abs(previous - 1.0) < 1e-12)
        #expect(maxVal <= 1.02)
    }

    @Test("T-03.6: 贝塞尔平滑后光标路径最大偏离 ≤ 1% 画布宽度")
    func cursorSmoothingWithinOnePercent() {
        var samples: [CursorSample] = []
        for i in 0...40 {
            let t = Int64(i) * 16_666
            let base = Double(i) / 40.0
            // 人为制造剧烈锯齿抖动（幅值 0.04），考验偏离钳制上限
            let jitter = (i % 2 == 0) ? 0.04 : -0.04
            samples.append(CursorSample(
                tUs: t,
                x: min(max(0, base), 1),
                y: min(max(0, 0.5 + jitter), 1)
            ))
        }

        let smoothed = CursorSmoother.smoothPath(samples)
        #expect(smoothed.count == samples.count)

        for (raw, smooth) in zip(samples, smoothed) {
            let deviation = hypot(smooth.x - raw.x, smooth.y - raw.y)
            #expect(deviation <= 0.01 + 1e-9, "最大偏离超出 1%：\(deviation)")
        }
    }

    @Test("独立光标状态正确计算点击波纹进度与按键叠加")
    func cursorStateRippleAndKeystroke() {
        let events = [
            MouseEvent(tUs: 1_000_000, type: .move, x: 0.2, y: 0.2),
            MouseEvent(tUs: 1_100_000, type: .leftDown, x: 0.4, y: 0.6),
            MouseEvent(tUs: 1_200_000, type: .keyDown, x: 0.4, y: 0.6, keyCombo: "⌘K"),
            MouseEvent(tUs: 2_000_000, type: .move, x: 0.8, y: 0.8)
        ]

        let state = CursorSmoother.state(atUs: 1_250_000, events: events)
        #expect(state != nil)
        #expect(state?.clickRippleProgress != nil)
        #expect(state?.activeKeystroke == "⌘K")

        // 超过波纹和按键显示时长后自动消失
        let later = CursorSmoother.state(atUs: 3_000_000, events: events)
        #expect(later?.clickRippleProgress == nil)
        #expect(later?.activeKeystroke == nil)
    }
}
