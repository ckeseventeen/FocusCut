import Foundation
import Testing
@testable import FocusCutCore

/// 时间类型与帧钟的测试。
@Suite("TimeTests")
struct TimeTests {

    // MARK: - TimeRange

    @Test("区间时长与有序性")
    func rangeDurationAndOrder() {
        let range = TimeRange(startUs: 1_000, endUs: 5_000)
        #expect(range.durationUs == 4_000)
        #expect(range.isOrdered)

        let reversed = TimeRange(startUs: 5_000, endUs: 1_000)
        #expect(reversed.durationUs == -4_000)
        #expect(!reversed.isOrdered)
    }

    @Test("区间包含判断：左闭右开")
    func rangeContains() {
        let range = TimeRange(startUs: 1_000, endUs: 5_000)
        #expect(range.contains(1_000))
        #expect(range.contains(4_999))
        #expect(!range.contains(5_000))
        #expect(!range.contains(999))
    }

    @Test("无序区间一律返回不包含，避免误判")
    func unorderedRangeContainsNothing() {
        let range = TimeRange(startUs: 5_000, endUs: 1_000)
        #expect(!range.contains(3_000))
        #expect(!range.contains(TimeRange(startUs: 2_000, endUs: 3_000)))
        #expect(!range.overlaps(TimeRange(startUs: 2_000, endUs: 3_000)))
    }

    @Test("区间嵌套与重叠")
    func rangeNestingAndOverlap() {
        let outer = TimeRange(startUs: 1_000, endUs: 9_000)
        #expect(outer.contains(TimeRange(startUs: 2_000, endUs: 3_000)))
        #expect(!outer.contains(TimeRange(startUs: 500, endUs: 3_000)))
        #expect(outer.overlaps(TimeRange(startUs: 8_000, endUs: 12_000)))
        #expect(!outer.overlaps(TimeRange(startUs: 9_000, endUs: 12_000)))
    }

    @Test("首尾相接不算重叠")
    func adjacentIsNotOverlap() {
        let first = TimeRange(startUs: 1_000, endUs: 5_000)
        let second = TimeRange(startUs: 5_000, endUs: 9_000)
        #expect(!first.overlaps(second))
        #expect(first.isAdjacentTo(second))
    }

    @Test("区间边界检查")
    func rangeWithinBounds() {
        #expect(TimeRange(startUs: 0, endUs: 1_000).isWithin(upperBoundUs: 1_000))
        #expect(!TimeRange(startUs: 0, endUs: 1_001).isWithin(upperBoundUs: 1_000))
        #expect(!TimeRange(startUs: -1, endUs: 1_000).isWithin(upperBoundUs: 1_000))
    }

    // MARK: - FrameClock

    @Test("帧号与微秒互转")
    func frameConversion() {
        let clock = FrameClock(fps: AppConstants.defaultFrameRate)
        #expect(clock.us(forFrame: 0) == 0)
        #expect(clock.us(forFrame: 60) == 1_000_000)
        #expect(clock.frameIndex(forUs: 1_000_000) == 60)
        #expect(clock.frameIndex(forUs: 999_999) == 59)
        #expect(clock.frameIndex(forUs: 0) == 0)
        #expect(clock.frameIndex(forUs: -100) == 0)
    }

    @Test("帧时长向下取整，精确换算靠 us(forFrame:)")
    func frameDurationTruncates() {
        let clock = FrameClock(fps: 60)
        // 1_000_000 / 60 = 16666.67 → 截断为 16666
        #expect(clock.frameDurationUs == 16_666)
        // 60 帧的精确起点仍然是整 1 秒，不是 16666 * 60 = 999960。
        #expect(clock.us(forFrame: 60) == 1_000_000)
    }

    @Test("帧数统计向下取整")
    func frameCount() {
        let clock = FrameClock(fps: 60)
        #expect(clock.frameCount(durationUs: 1_000_000) == 60)
        #expect(clock.frameCount(durationUs: 999_999) == 59)
        #expect(clock.frameCount(durationUs: 0) == 0)
        #expect(clock.frameCount(durationUs: -1) == 0)
    }

    @Test("吸附到帧边界与往返幂等")
    func snapToFrame() {
        let clock = FrameClock(fps: 60)
        #expect(clock.snapToFrame(1_000_000) == 1_000_000)
        #expect(clock.snapToFrame(1_010_000) == 1_000_000)
        #expect(clock.snapToFrame(1_016_667) == 1_016_667)
        #expect(clock.snapToFrame(1_016_666) == 1_000_000)
        for frame in 0..<120 {
            let us = clock.us(forFrame: frame)
            #expect(clock.frameIndex(forUs: us) == frame)
            #expect(clock.snapToFrame(us) == us)
        }
    }

    @Test("画布帧率构造帧钟")
    func canvasClock() {
        let canvas = Canvas(width: 3840, height: 2160, fps: 30)
        #expect(canvas.clock.fps == 30)
        #expect(canvas.clock.us(forFrame: 30) == 1_000_000)
    }
}
