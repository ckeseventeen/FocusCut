import Foundation

/// 磁盘空间预检报告（spec.md §3 / §4）。
public struct DiskPreflightReport: Codable, Equatable, Sendable {
    public let estimatedMinutes: Int
    public let bytesPerMinute: Int64
    public let requiredBytes: Int64
    public let availableBytes: Int64
    public let isSufficient: Bool
    public let message: String

    public init(
        estimatedMinutes: Int,
        bytesPerMinute: Int64,
        requiredBytes: Int64,
        availableBytes: Int64
    ) {
        self.estimatedMinutes = estimatedMinutes
        self.bytesPerMinute = bytesPerMinute
        self.requiredBytes = requiredBytes
        self.availableBytes = availableBytes
        self.isSufficient = availableBytes >= requiredBytes
        if isSufficient {
            self.message = "磁盘空间充足"
        } else {
            let needGB = Double(requiredBytes) / 1_000_000_000.0
            let availGB = Double(availableBytes) / 1_000_000_000.0
            self.message = String(format: "磁盘空间不足：录 %d 分钟需约 %.1f GB，当前仅剩 %.1f GB", estimatedMinutes, needGB, availGB)
        }
    }
}

/// 磁盘占用与导出大小统一估算器（替换 `SkeletonPlaceholders` 硬编码）。
public enum DiskEstimator {

    /// 估算多源分轨录制每分钟写入字节数。
    public static func bytesPerMinute(for trackTypes: Set<TrackType>) -> Int64 {
        var total: Int64 = 0
        if trackTypes.contains(.macScreen) { total += AppConstants.macScreenBytesPerMinute }
        if trackTypes.contains(.iosScreen) { total += AppConstants.iosScreenBytesPerMinute }
        if trackTypes.contains(.camera) { total += AppConstants.cameraBytesPerMinute }
        if trackTypes.contains(.microphone) || trackTypes.contains(.systemAudio) {
            total += AppConstants.microphoneBytesPerMinute
        }
        return total
    }

    /// 执行磁盘空间预检。
    public static func preflight(
        trackTypes: Set<TrackType>,
        availableBytes: Int64,
        durationMinutes: Int = AppConstants.defaultPreflightDurationMinutes
    ) -> DiskPreflightReport {
        let bpm = bytesPerMinute(for: trackTypes)
        let required = bpm * Int64(max(1, durationMinutes))
        return DiskPreflightReport(
            estimatedMinutes: durationMinutes,
            bytesPerMinute: bpm,
            requiredBytes: required,
            availableBytes: max(0, availableBytes)
        )
    }

    /// 估算导出文件体积（字节）。
    public static func estimatedExportBytes(
        width: Int,
        durationUs: Int64,
        isGIF: Bool = false,
        isFCPXML: Bool = false,
        isSRT: Bool = false,
        isWAV: Bool = false
    ) -> Int64 {
        if isSRT {
            return 8_192
        }
        if isFCPXML {
            return 16_384
        }
        let minutes = max(1, (durationUs + 59_999_999) / 60_000_000)
        if isWAV {
            return AppConstants.microphoneBytesPerMinute * minutes
        }
        if isGIF {
            return AppConstants.exportGifBytesPerMinute * minutes
        }
        let bpm = width >= 3840 ? AppConstants.export4kBytesPerMinute : AppConstants.export1080pBytesPerMinute
        return bpm * minutes
    }
}
