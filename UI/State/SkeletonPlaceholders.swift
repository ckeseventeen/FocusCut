import Foundation

/// 预检与演示夹具数值助手（真实估算统一走 `FocusCutCore.DiskEstimator`）。
enum SkeletonPlaceholders {

    /// 演示夹具假定的可用磁盘空间。
    static let availableDiskBytes: Int64 = 180_000_000_000

    /// 演示夹具假定的「录制中」已录时长。
    static let recordingDurationUs: Int64 = 74_000_000

    /// 演示夹具假定的磁盘不足场景：可用空间。
    static let insufficientDiskBytes: Int64 = 2_400_000_000

    /// 每分钟素材写入体积估算（委托给 `DiskEstimator`）。
    static func estimatedBytesPerMinute(selectedKinds: Set<RecorderModel.Source.Kind>) -> Int64 {
        let trackTypes = Set(selectedKinds.map { kind -> TrackType in
            switch kind {
            case .macScreen: return .macScreen
            case .iosScreen: return .iosScreen
            case .camera: return .camera
            case .microphone: return .microphone
            }
        })
        return DiskEstimator.bytesPerMinute(for: trackTypes)
    }

    /// 导出体积估算（委托给 `DiskEstimator`）。
    static func estimatedExportBytes(spec: ExportModel.Spec, durationUs: Int64) -> Int64 {
        switch spec {
        case .hd1080:
            return DiskEstimator.estimatedExportBytes(width: 1920, durationUs: durationUs)
        case .uhd4k60:
            return DiskEstimator.estimatedExportBytes(width: 3840, durationUs: durationUs)
        case .vertical3x4:
            return DiskEstimator.estimatedExportBytes(width: 1440, durationUs: durationUs)
        case .wav:
            return DiskEstimator.estimatedExportBytes(width: 1920, durationUs: durationUs, isWAV: true)
        case .gif:
            return DiskEstimator.estimatedExportBytes(width: 960, durationUs: durationUs, isGIF: true)
        case .fcpxml:
            return DiskEstimator.estimatedExportBytes(width: 1920, durationUs: durationUs, isFCPXML: true)
        case .srt:
            return DiskEstimator.estimatedExportBytes(width: 1920, durationUs: durationUs, isSRT: true)
        }
    }
}
