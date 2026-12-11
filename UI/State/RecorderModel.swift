import Foundation

/// 菜单栏录制器的状态机。
///
/// 阶段（ui.md §2 + D14）：
/// `idle` → `preflight`（磁盘预检 + 权限检查）→ `recording` ⇄ `paused` → `finalizing` → `idle`。
/// 预检不过停在 `blocked`，不进入录制态。
///
/// 骨架阶段：状态流转是真的（点按钮会走完整条链），但**不发起任何真实采集**——
/// 采集由 W2 的 T-10 ~ T-12 落地。
@MainActor
@Observable
final class RecorderModel {

    /// 录制阶段。
    enum Phase: Equatable {
        /// 待命：可以勾选源、可以点开始。
        case idle
        /// 预检中：磁盘空间与权限。
        case preflight
        /// 预检不通过，附原因。
        case blocked(BlockReason)
        /// 录制中。
        case recording
        /// 已暂停。
        case paused
        /// 收尾中：补齐工程元信息、把 `state` 改成 `ready`。
        case finalizing

        var isRecordingOrPaused: Bool {
            self == .recording || self == .paused
        }
    }

    /// 预检不通过的原因。
    enum BlockReason: Equatable {
        /// 磁盘空间不足。带所需与可用数值（ui.md §2：空间不足时显示所需数值）。
        case diskInsufficient(requiredBytes: Int64, availableBytes: Int64)
        /// 一项必需权限未授权。
        case permissionDenied(PermissionKind)
        /// 一个源都没选。
        case noSourceSelected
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

            /// 是否属于「画面源」。ui.md §3：没有画面源时不能开始录制。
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

        /// 源的可用性。不可用的源显示为不可选并说明原因（ui.md §2）。
        enum Availability: Equatable {
            case available
            /// 被别的应用占用。
            case occupied(String)
            /// 设备未连接 / 未信任。
            case unavailable(String)
        }

        let id: String
        let kind: Kind
        /// 设备名，例如 `iPad Pro`、`Shure MV7`。
        let device: String?
        var isSelected: Bool
        let availability: Availability

        var isSelectable: Bool {
            availability == .available
        }

        /// 副标题：设备名；没有设备名时用类型名。
        var subtitle: String {
            device ?? kind.title
        }

        /// 不可选时显示的原因。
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
    /// 可用磁盘空间（字节）。骨架阶段是占位值。
    private(set) var availableDiskBytes: Int64
    /// 已录时长（微秒）。骨架阶段是占位值，真实值由采集层写入。
    private(set) var recordedDurationUs: Int64 = 0
    /// 预计写入速度（字节/分钟），随勾选的源变化。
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

    var selectedSources: [Source] {
        sources.filter(\.isSelected)
    }

    var selectedPictureSources: [Source] {
        selectedSources.filter { $0.kind.isPictureSource }
    }

    /// 是否可以开始录制（空状态：没有画面源时按钮禁用）。
    var canStart: Bool {
        phase == .idle && !selectedPictureSources.isEmpty
    }

    /// 空状态文案（ui.md §3）。
    var emptyHint: String? {
        guard phase == .idle, selectedPictureSources.isEmpty else { return nil }
        return "至少选择一个画面源"
    }

    /// 预检的磁盘需求：按 30 分钟素材估算。
    var requiredDiskBytes: Int64 {
        estimatedBytesPerMinute * 30
    }

    /// 已选源里权限未授权的项。
    var missingPermissions: [PermissionKind] {
        let needed = Set(selectedSources.map(\.kind.requiredPermission))
        return PermissionKind.allCases.filter { needed.contains($0) && permissions.status(of: $0) != .granted }
    }

    // MARK: - 操作

    func toggle(_ sourceID: String) {
        guard phase == .idle,
              let index = sources.firstIndex(where: { $0.id == sourceID }),
              sources[index].isSelectable else { return }
        sources[index].isSelected.toggle()
    }

    /// 开始录制：先预检，通过才进入录制态（ui.md §2）。
    func start() {
        guard phase == .idle else { return }
        phase = .preflight

        guard !selectedPictureSources.isEmpty else {
            phase = .blocked(.noSourceSelected)
            return
        }
        if let missing = missingPermissions.first {
            phase = .blocked(.permissionDenied(missing))
            return
        }
        guard availableDiskBytes >= requiredDiskBytes else {
            phase = .blocked(.diskInsufficient(
                requiredBytes: requiredDiskBytes,
                availableBytes: availableDiskBytes
            ))
            return
        }
        recordedDurationUs = 0
        phase = .recording
    }

    func pause() {
        guard phase == .recording else { return }
        phase = .paused
    }

    func resume() {
        guard phase == .paused else { return }
        phase = .recording
    }

    func stop() {
        guard phase.isRecordingOrPaused else { return }
        phase = .finalizing
    }

    /// 收尾完成，回到待命。
    func finishFinalizing() {
        guard phase == .finalizing else { return }
        phase = .idle
        recordedDurationUs = 0
    }

    /// 采集层写入已录时长（W2 的 T-10 ~ T-12 调用）。
    func updateRecordedDuration(_ us: Int64) {
        guard phase.isRecordingOrPaused else { return }
        recordedDurationUs = max(0, us)
    }

    /// 采集层写入可用磁盘空间。
    func updateAvailableDiskBytes(_ bytes: Int64) {
        availableDiskBytes = max(0, bytes)
    }

    /// 解除预检阻塞，回到待命重新选择。
    func dismissBlock() {
        guard case .blocked = phase else { return }
        phase = .idle
    }
}
