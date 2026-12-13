import Foundation

/// 采集设备展示与选择条目（供 `RecorderModel` 统一管理多显示器 / 多摄像头 / 多麦克风 / 多 iOS 设备）。
struct DeviceChoice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

/// 录制输出规格（1080p30 / 1080p60 / 4K60）。
enum RecordingQuality: String, CaseIterable, Identifiable, Equatable, Sendable {
    case hd1080p30 = "1080p30"
    case hd1080p60 = "1080p60"
    case uhd4k60 = "4k60"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hd1080p30: return "1080p 30fps"
        case .hd1080p60: return "1080p 60fps"
        case .uhd4k60: return "4K 60fps"
        }
    }

    var canvas: Canvas {
        switch self {
        case .hd1080p30: return Canvas(width: 1920, height: 1080, fps: 30)
        case .hd1080p60: return Canvas(width: 1920, height: 1080, fps: AppConstants.defaultFrameRate)
        case .uhd4k60: return Canvas(width: 3840, height: 2160, fps: AppConstants.defaultFrameRate)
        }
    }
}
