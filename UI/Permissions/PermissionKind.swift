import Foundation

/// 四项系统权限（D10：按需申请）。
///
/// 骨架阶段只做状态展示与跳转，不主动申请——真实申请由 W2 的采集层在第一次用到对应功能时发起。
enum PermissionKind: String, CaseIterable, Identifiable, Sendable {

    case screenRecording
    case camera
    case microphone
    case accessibility

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenRecording: return "屏幕录制"
        case .camera: return "摄像头"
        case .microphone: return "麦克风"
        case .accessibility: return "辅助功能"
        }
    }

    /// 就地提示里的一句话说明（ui.md §3「未授权」）。
    var deniedHint: String {
        switch self {
        case .screenRecording: return "需要屏幕录制权限才能采集 Mac 屏幕画面"
        case .camera: return "需要摄像头权限才能录制人像画面"
        case .microphone: return "需要麦克风权限才能录制口播音轨"
        case .accessibility: return "需要辅助功能权限才能记录鼠标轨迹，用于自动缩放"
        }
    }

    /// 授权后能做什么，用于在提示里给出替代方式。
    var alternative: String {
        switch self {
        case .screenRecording: return "不授权时可以只录摄像头和麦克风"
        case .camera: return "不授权时成片里没有人像层"
        case .microphone: return "不授权时没有口播音轨，无法转写和粗剪"
        case .accessibility: return "不授权时没有自动缩放，可在时间条上手动加"
        }
    }
}

/// 单项权限的状态。
enum PermissionStatus: String, Equatable, Sendable {
    /// 还没申请过（按需申请：第一次用到时才问）。
    case notDetermined
    case granted
    case denied
}

/// 权限状态表。
///
/// 骨架阶段的状态来自夹具；真实实现由 W2 的采集层写入。
@MainActor
@Observable
final class PermissionStore {

    private(set) var statuses: [PermissionKind: PermissionStatus]

    init(statuses: [PermissionKind: PermissionStatus] = [:]) {
        self.statuses = statuses
    }

    func status(of kind: PermissionKind) -> PermissionStatus {
        statuses[kind] ?? .notDetermined
    }

    func set(_ status: PermissionStatus, for kind: PermissionKind) {
        statuses[kind] = status
    }

    /// 是否全部已授权。
    var allGranted: Bool {
        PermissionKind.allCases.allSatisfy { status(of: $0) == .granted }
    }
}
