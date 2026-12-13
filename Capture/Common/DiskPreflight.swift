import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 录制前真实磁盘空间检测与估算（结合 `DiskEstimator`）。
public enum DiskPreflight {

    /// 读取目标路径所在磁盘卷的可用字节数。
    public static func availableBytes(at url: URL) -> Int64 {
        let probe = existingDirectory(for: url)
        guard let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let capacity = values.volumeAvailableCapacityForImportantUsage else {
            if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: probe.path),
               let freeSize = attrs[.systemFreeSize] as? NSNumber {
                return freeSize.int64Value
            }
            return 0
        }
        return capacity
    }

    /// 根据待录制轨道与目标目录执行磁盘预检。
    public static func check(
        trackTypes: Set<TrackType>,
        destinationRoot: URL,
        durationMinutes: Int = AppConstants.defaultPreflightDurationMinutes
    ) -> DiskPreflightReport {
        let free = availableBytes(at: destinationRoot)
        return DiskEstimator.preflight(
            trackTypes: trackTypes,
            availableBytes: free,
            durationMinutes: durationMinutes
        )
    }

    private static func existingDirectory(for url: URL) -> URL {
        var current = url
        let manager = FileManager.default
        while !manager.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return current
    }
}
