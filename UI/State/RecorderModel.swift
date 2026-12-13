import Foundation

/// 菜单栏录制器的状态机。
///
/// 阶段（ui.md §2 + D14）：
/// `idle` → `preflight`（磁盘预检 + 权限检查）→ `recording` ⇄ `paused` → `finalizing` → `idle`。
/// 预检不过停在 `blocked`，不进入录制态。
@MainActor
@Observable
final class RecorderModel {

    /// 录制阶段。
    enum Phase: Equatable {
        case idle
        case preflight
        case blocked(BlockReason)
        case recording
        case paused
        case finalizing

        var isRecordingOrPaused: Bool {
            self == .recording || self == .paused
        }

        var isActiveSession: Bool {
            self == .recording || self == .paused || self == .finalizing
        }
    }

    /// 预检不通过或启动失败的原因。
    enum BlockReason: Equatable {
        case diskInsufficient(requiredBytes: Int64, availableBytes: Int64)
        case permissionDenied(PermissionKind)
        case noSourceSelected
        case message(String)
    }

    /// 一个可勾选的采集源。
    struct Source: Identifiable, Equatable {

        enum Kind: String, CaseIterable, Equatable {
            case macScreen
            case iosScreen
            case camera
            case microphone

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

            var isPictureSource: Bool {
                self == .macScreen || self == .iosScreen
            }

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

    private(set) var phase: Phase = .idle
    private(set) var sources: [Source]
    private(set) var permissions: PermissionStore
    private(set) var availableDiskBytes: Int64
    private(set) var recordedDurationUs: Int64 = 0

    /// 可选：指定采集单窗口 ID（nil 表示整个主显示器）。
    var selectedWindowID: UInt32?
    var selectedWindowTitle: String?
    /// 录制时需排除的敏感窗口 ID（如密码管理器）。
    var excludedWindowIDs: Set<UInt32> = []

    var onStartRecording: (() -> Void)?
    var onPauseRecording: (() -> Void)?
    var onResumeRecording: (() -> Void)?
    var onStopRecording: (() -> Void)?
    var onRequestPermission: ((PermissionKind) -> Void)?
    var onRefreshPermissions: (() -> Void)?
    var onResolvePermissionsThenStart: (([PermissionKind]) -> Void)?

    var estimatedBytesPerMinute: Int64 {
        SkeletonPlaceholders.estimatedBytesPerMinute(selectedKinds: Set(selectedSources.map(\.kind)))
    }

    init(
        sources: [Source],
        permissions: PermissionStore,
        availableDiskBytes: Int64 = SkeletonPlaceholders.availableDiskBytes
    ) {
        self.sources = sources
        self.permissions = permissions
        self.availableDiskBytes = availableDiskBytes
    }

    // MARK: - 派生状态

    var selectedSources: [Source] { sources.filter(\.isSelected) }
    var selectedPictureSources: [Source] { selectedSources.filter { $0.kind.isPictureSource } }
    var canStart: Bool { phase == .idle && !selectedPictureSources.isEmpty }

    var emptyHint: String? {
        guard phase == .idle, selectedPictureSources.isEmpty else { return nil }
        return "至少选择一个画面源"
    }

    var requiredDiskBytes: Int64 {
        estimatedBytesPerMinute * Int64(AppConstants.defaultPreflightDurationMinutes)
    }

    var missingPermissions: [PermissionKind] {
        let needed = Set(selectedSources.map(\.kind.requiredPermission))
        return PermissionKind.allCases.filter { needed.contains($0) && permissions.status(of: $0) != .granted }
    }

    var scopeSummary: String {
        let base = selectedWindowTitle ?? "主显示器全屏"
        if excludedWindowIDs.isEmpty { return base }
        return "\(base) · 已排除 \(excludedWindowIDs.count) 个窗口"
    }

    // MARK: - 操作

    func toggle(_ sourceID: String) {
        guard phase == .idle,
              let index = sources.firstIndex(where: { $0.id == sourceID }),
              sources[index].isSelectable else { return }
        sources[index].isSelected.toggle()
        if sources[index].isSelected {
            let perm = sources[index].kind.requiredPermission
            if permissions.status(of: perm) == .notDetermined {
                onRequestPermission?(perm)
            }
        }
    }

    func toggleExcludedWindow(_ windowID: UInt32) {
        if excludedWindowIDs.contains(windowID) {
            excludedWindowIDs.remove(windowID)
        } else {
            excludedWindowIDs.insert(windowID)
        }
    }

    func selectCaptureWindow(id: UInt32?, title: String?) {
        selectedWindowID = id
        selectedWindowTitle = title
    }

    func start() {
        guard phase == .idle else { return }
        phase = .preflight

        guard !selectedPictureSources.isEmpty else {
            phase = .blocked(.noSourceSelected)
            return
        }
        let missing = missingPermissions
        if let onResolvePermissionsThenStart {
            onResolvePermissionsThenStart(missing)
            return
        }
        if !missing.isEmpty {
            if let first = missing.first {
                phase = .blocked(.permissionDenied(first))
            }
            return
        }
        completePreflightAndStart()
    }

    func requestPermission(_ kind: PermissionKind) {
        onRequestPermission?(kind)
    }

    func refreshPermissions() {
        onRefreshPermissions?()
    }

    func completePreflightAndStart() {
        guard phase == .preflight else { return }
        guard availableDiskBytes >= requiredDiskBytes else {
            phase = .blocked(.diskInsufficient(
                requiredBytes: requiredDiskBytes,
                availableBytes: availableDiskBytes
            ))
            return
        }
        recordedDurationUs = 0
        if let onStartRecording {
            // 有真实采集回调时保持 preflight 启动态，待 RecordingSession.start 成功后再切入 .recording。
            onStartRecording()
        } else {
            phase = .recording
        }
    }

    func confirmRecordingStarted() {
        guard phase == .preflight else { return }
        recordedDurationUs = 0
        phase = .recording
    }

    /// 热插拔刷新硬件源可用状态，保留用户对仍可用源的选择，自动取消已拔出设备。
    func syncDevices(ios: String?, camera: String?, microphone: String?) {
        sources = sources.map { src in
            switch src.kind {
            case .macScreen:
                return src
            case .iosScreen:
                if let ios {
                    let wasUnavailable = !src.isSelectable
                    return Source(
                        id: src.id,
                        kind: .iosScreen,
                        device: ios,
                        isSelected: wasUnavailable ? false : src.isSelected,
                        availability: .available
                    )
                }
                return Source(
                    id: src.id,
                    kind: .iosScreen,
                    device: nil,
                    isSelected: false,
                    availability: .unavailable("未连接已信任 iOS 设备")
                )
            case .camera:
                if let camera {
                    let wasUnavailable = !src.isSelectable
                    return Source(
                        id: src.id,
                        kind: .camera,
                        device: camera,
                        isSelected: wasUnavailable ? false : src.isSelected,
                        availability: .available
                    )
                }
                return Source(
                    id: src.id,
                    kind: .camera,
                    device: nil,
                    isSelected: false,
                    availability: .unavailable("未检测到摄像头")
                )
            case .microphone:
                if let microphone {
                    let wasUnavailable = !src.isSelectable
                    return Source(
                        id: src.id,
                        kind: .microphone,
                        device: microphone,
                        isSelected: wasUnavailable ? true : src.isSelected,
                        availability: .available
                    )
                }
                return Source(
                    id: src.id,
                    kind: .microphone,
                    device: nil,
                    isSelected: false,
                    availability: .unavailable("未检测到麦克风")
                )
            }
        }
    }

    func blockPreflight(_ reason: BlockReason) {
        guard phase == .preflight else { return }
        phase = .blocked(reason)
    }

    func pause() {
        guard phase == .recording else { return }
        phase = .paused
        onPauseRecording?()
    }

    func resume() {
        guard phase == .paused else { return }
        phase = .recording
        onResumeRecording?()
    }

    func stop() {
        guard phase.isRecordingOrPaused else { return }
        phase = .finalizing
        onStopRecording?()
    }

    func finishFinalizing() {
        guard phase == .finalizing else { return }
        phase = .idle
        recordedDurationUs = 0
    }

    func failWithMessage(_ message: String) {
        phase = .blocked(.message(message))
    }

    func updateRecordedDuration(_ us: Int64) {
        guard phase.isRecordingOrPaused else { return }
        recordedDurationUs = max(0, us)
    }

    func updateAvailableDiskBytes(_ bytes: Int64) {
        availableDiskBytes = max(0, bytes)
    }

    func dismissBlock() {
        guard case .blocked = phase else { return }
        phase = .idle
        onRefreshPermissions?()
    }
}
