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

/// 录制期间悬浮预览小窗的显示模式（完整组合 vs 仅人像）。
enum FloatingPreviewMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case composite = "composite"
    case portraitOnly = "portrait_only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .composite: return "完整组合"
        case .portraitOnly: return "仅人像"
        }
    }
}

enum RecorderPhase: Equatable {
    case idle
    case preflight
    case blocked(RecorderBlockReason)
    case recording
    case paused
    case finalizing

    var isRecordingOrPaused: Bool { self == .recording || self == .paused }
    var isActiveSession: Bool { self == .recording || self == .paused || self == .finalizing }
}

enum RecorderBlockReason: Equatable {
    case diskInsufficient(requiredBytes: Int64, availableBytes: Int64)
    case permissionDenied(PermissionKind)
    case noSourceSelected
    case message(String)
}

/// 根据已选采集源推导的录制模式（支持录屏组合 / 人像单轨口播 / 纯口播）。
enum RecordingMode: String, Equatable, Sendable {
    case screen
    case cameraOnly
    case audioOnly
    case none

    var shortTitle: String {
        switch self {
        case .screen: return "录屏录制"
        case .cameraOnly: return "人像口播"
        case .audioOnly: return "纯口播"
        case .none: return "未选源"
        }
    }

    var systemImage: String {
        switch self {
        case .screen: return "display"
        case .cameraOnly: return "person.crop.rectangle"
        case .audioOnly: return "waveform"
        case .none: return "nosign"
        }
    }

    var idlePreviewBadge: String {
        switch self {
        case .screen: return "实时组合预监"
        case .cameraOnly: return "人像口播预监"
        case .audioOnly: return "纯口播预监"
        case .none: return "等待选择采集源"
        }
    }

    var activePreviewBadge: String {
        switch self {
        case .screen: return "实时组合录制"
        case .cameraOnly: return "人像口播录制"
        case .audioOnly: return "纯口播录制"
        case .none: return "录制中"
        }
    }
}

struct RecorderSource: Identifiable, Equatable {
    enum Kind: String, CaseIterable, Equatable {
        case macScreen, iosScreen, camera, microphone

        var title: String {
            switch self {
            case .macScreen: return "Mac 屏幕"
            case .iosScreen: return "iPhone / iPad 屏幕"
            case .camera: return "摄像头"
            case .microphone: return "麦克风"
            }
        }

        var systemImage: String {
            switch self {
            case .macScreen: return "display"
            case .iosScreen: return "ipad"
            case .camera: return "video"
            case .microphone: return "mic"
            }
        }

        var isScreenSource: Bool { self == .macScreen || self == .iosScreen }
        var isPictureSource: Bool { self == .macScreen || self == .iosScreen || self == .camera }

        var requiredPermission: PermissionKind {
            switch self {
            case .macScreen, .iosScreen: return .screenRecording
            case .camera: return .camera
            case .microphone: return .microphone
            }
        }
    }

    enum Availability: Equatable {
        case available
        case occupied(String)
        case unavailable(String)
    }

    let id: String
    let kind: Kind
    let device: String?
    var isSelected: Bool
    let availability: Availability

    var isSelectable: Bool { availability == .available }
    var subtitle: String { device ?? kind.title }

    var unavailableReason: String? {
        switch availability {
        case .available: return nil
        case .occupied(let by): return "正被 \(by) 占用"
        case .unavailable(let why): return why
        }
    }
}
