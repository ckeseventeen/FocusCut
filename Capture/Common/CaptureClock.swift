import Foundation
import CoreMedia

/// 统一主机时钟基准与媒体时间换算（spec.md §3 / §6.4 / D2）。
public enum CaptureClock {

    /// 当前主机单调时钟时间（微秒，`Int64`）。
    public static func hostNowUs() -> Int64 {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        return microseconds(from: now)
    }

    /// 把 `CMTime` 无浮点漂移地换算为整数微秒。
    public static func microseconds(from time: CMTime) -> Int64 {
        guard time.isValid, !time.isIndefinite, time.timescale != 0 else { return 0 }
        let scaled = CMTimeConvertScale(time, timescale: 1_000_000, method: .default)
        return scaled.value
    }

    /// 把整数微秒换算为 `CMTime`（百万分之一秒尺度）。
    public static func cmTime(fromUs us: Int64) -> CMTime {
        CMTime(value: us, timescale: 1_000_000)
    }

    /// 计算相对录制起点的媒体偏移（微秒）。
    public static func offsetUs(fromSessionStartUs startUs: Int64, sampleTimeUs: Int64) -> Int64 {
        max(0, sampleTimeUs - startUs)
    }
}
