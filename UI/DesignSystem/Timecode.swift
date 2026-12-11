import Foundation

/// 时间码显示。
///
/// 输入一律是 `Int64` 微秒（D2），换算全部用整数运算——显示层也不引入浮点时间。
enum Timecode {

    /// 微秒 → `mm:ss.cc`（厘秒两位）。
    ///
    /// 四舍五入到厘秒；负值按 0 处理（播放头不会为负，防御性处理）。
    static func string(us: Int64) -> String {
        let clamped = max(0, us)
        let totalCentis = (clamped + 5_000) / 10_000
        let minutes = Int(totalCentis / 6_000)
        let seconds = Int((totalCentis % 6_000) / 100)
        let centis = Int(totalCentis % 100)
        return String(format: "%02d:%02d.%02d", minutes, seconds, centis)
    }

    /// 微秒 → `m 分 s 秒`，用于「时长」这类不需要精确到帧的文案。
    static func duration(us: Int64) -> String {
        let clamped = max(0, us)
        let totalSeconds = (clamped + 500_000) / 1_000_000
        let minutes = Int(totalSeconds / 60)
        let seconds = Int(totalSeconds % 60)
        if minutes == 0 {
            return "\(seconds) 秒"
        }
        return "\(minutes) 分 \(seconds) 秒"
    }

    /// 字节 → `1.2 GB` / `340 MB`。
    ///
    /// 这里用浮点是因为「体积」不是时间，不受 D2 约束；取一位小数够估读。
    static func bytes(_ value: Int64) -> String {
        let megabytes = Double(value) / 1_000_000
        if megabytes >= 1_000 {
            return String(format: "%.1f GB", megabytes / 1_000)
        }
        return String(format: "%.0f MB", megabytes)
    }

    /// ISO 8601 时间戳 → `2026-12-11 10:00`。
    ///
    /// 纯字符串裁剪，不经过 `Date`：`project.json` 的 `createdAt` 本来就是字符串，
    /// 显示层没必要再引入一层浮点时间。
    static func readableTimestamp(_ iso: String) -> String {
        let parts = iso.split(separator: "T", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return iso }
        let clock = parts[1].hasSuffix("Z") ? parts[1].dropLast() : parts[1]
        let hourMinute = clock.split(separator: ":").prefix(2).joined(separator: ":")
        return hourMinute.isEmpty ? String(parts[0]) : "\(parts[0]) \(hourMinute)"
    }
}
