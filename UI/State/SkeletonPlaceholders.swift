import Foundation

/// 骨架阶段的占位数值。
///
/// **这些数字不是实测值**。真实数值来自：
/// - 磁盘估算公式：T-07 技术验证
/// - 录制时长：W2 的采集层
/// - 导出体积：T-14 最小导出实测
///
/// 集中放在这里，是为了让占位值一眼可见、替换时只改一处，不会散落在各个视图里。
enum SkeletonPlaceholders {

    /// 骨架阶段假定的可用磁盘空间。
    static let availableDiskBytes: Int64 = 180_000_000_000

    /// 骨架阶段假定的「录制中」已录时长。
    static let recordingDurationUs: Int64 = 74_000_000

    /// 骨架阶段假定的磁盘不足场景：可用空间。
    static let insufficientDiskBytes: Int64 = 2_400_000_000

    /// 每分钟素材的体积估算（字节）。
    ///
    /// T-07 会实测 4K60 ProRes 422 LT 的真实码率并替换这里。
    static func estimatedBytesPerMinute(selectedKinds: Set<RecorderModel.Source.Kind>) -> Int64 {
        var total: Int64 = 0
        if selectedKinds.contains(.macScreen) { total += 900_000_000 }
        if selectedKinds.contains(.iosScreen) { total += 600_000_000 }
        if selectedKinds.contains(.camera) { total += 400_000_000 }
        if selectedKinds.contains(.microphone) { total += 30_000_000 }
        return total
    }

    /// 导出体积估算（字节）。
    ///
    /// T-14 实测后替换。
    static func estimatedExportBytes(spec: ExportModel.Spec, durationUs: Int64) -> Int64 {
        let bytesPerMinute: Int64 = switch spec {
        case .hd1080: 120_000_000
        case .uhd4k60: 480_000_000
        }
        let minutes = max(1, (durationUs + 59_999_999) / 60_000_000)
        return bytesPerMinute * minutes
    }
}
