import Foundation
import CoreGraphics

/// 菜单栏与独立录制控制台共享的录制器状态机（多设备选择、画质/内录/预检、实时组合预览与悬浮小窗）。
@MainActor
@Observable
final class RecorderModel {

    typealias Phase = RecorderPhase
    typealias BlockReason = RecorderBlockReason
    typealias Source = RecorderSource

    private(set) var phase: Phase = .idle
    private(set) var sources: [Source]
    private(set) var permissions: PermissionStore
    private(set) var availableDiskBytes: Int64
    private(set) var recordedDurationUs: Int64 = 0

    // 多设备候选列表及当前选中 ID
    private(set) var availableDisplays: [DeviceChoice] = []
    private(set) var availableWindows: [WindowDescriptor] = []
    private(set) var availableIOSDevices: [DeviceChoice] = []
    private(set) var availableCameras: [DeviceChoice] = []
    private(set) var availableMicrophones: [DeviceChoice] = []
    var selectedDisplayID: String?
    var selectedIOSDeviceID: String?
    var selectedCameraID: String?
    var selectedMicrophoneID: String?

    var selectedWindowID: UInt32?
    var selectedWindowTitle: String?
    var excludedWindowIDs: Set<UInt32> = []

    var recordingQuality: RecordingQuality = .uhd4k60
    var preflightDurationMinutes: Int = AppConstants.defaultPreflightDurationMinutes
    var captureSystemAudio: Bool = false
    var projectNameDraft: String = ""
    var autoTranscribeAfterRecording: Bool = true
    var workspaceDisplayName: String = ""
    var quickWorkspaceTargets: [WorkspaceRouting.ProjectRecordingTarget] = []
    private(set) var bypassDiskSoftWarning: Bool = false

    // 录前 + 录中实时组合预览与人像预设
    var liveScreenPreviewImage: CGImage?
    var liveCameraPreviewImage: CGImage?
    var previewWallpaper: String = "gradient_midnight"
    var previewPortraitMode: String = "blur_background"
    var previewPortraitShape: String = "circle"
    var previewPortraitCorner: String = "bottom_right"
    var previewPortraitScale: Double = AppConstants.portraitDefaultScale
    var previewPortraitMirrored: Bool = false
    var showFloatingPreviewHUD: Bool = true {
        didSet {
            if showFloatingPreviewHUD != oldValue {
                onFloatingHUDNeedsSync?()
            }
        }
    }
    var floatingPreviewMode: FloatingPreviewMode = .composite {
        didSet {
            if floatingPreviewMode != oldValue {
                onFloatingHUDNeedsSync?()
            }
        }
    }

    var onStartRecording: (() -> Void)?
    var onPauseRecording: (() -> Void)?
    var onResumeRecording: (() -> Void)?
    var onStopRecording: (() -> Void)?
    var onRequestPermission: ((PermissionKind) -> Void)?
    var onRefreshPermissions: (() -> Void)?
    var onResolvePermissionsThenStart: (([PermissionKind]) -> Void)?
    var onLivePreviewNeedsRefresh: (() -> Void)?
    var onFloatingHUDNeedsSync: (() -> Void)?
    var onOpenFloatingHUDRequested: (() -> Void)?
    var onSelectWorkspaceDirectory: ((URL) -> Void)?
    var onBrowseWorkspaceDirectory: (() -> Void)?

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

    var selectedSources: [Source] { sources.filter(\.isSelected) }
    var selectedScreenSources: [Source] { selectedSources.filter { $0.kind.isScreenSource } }
    var selectedPictureSources: [Source] { selectedSources.filter { $0.kind.isPictureSource } }
    var canStart: Bool { phase == .idle && !selectedSources.isEmpty }
    var canBypassDiskWarning: Bool { availableDiskBytes >= AppConstants.minimumRecordingDiskBytes }

    var recordingMode: RecordingMode {
        if !selectedScreenSources.isEmpty { return .screen }
        if isCameraSelected { return .cameraOnly }
        if selectedSources.contains(where: { $0.kind == .microphone }) { return .audioOnly }
        return .none
    }

    var emptyHint: String? {
        guard phase == .idle, selectedSources.isEmpty else { return nil }
        return "至少选择一个采集源"
    }

    var requiredDiskBytes: Int64 {
        estimatedBytesPerMinute * Int64(max(1, preflightDurationMinutes))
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
        onLivePreviewNeedsRefresh?()
    }

    func toggleExcludedWindow(_ windowID: UInt32) {
        if excludedWindowIDs.contains(windowID) { excludedWindowIDs.remove(windowID) }
        else { excludedWindowIDs.insert(windowID) }
        onLivePreviewNeedsRefresh?()
    }

    func selectCaptureWindow(id: UInt32?, title: String?) {
        selectedWindowID = id
        selectedWindowTitle = title
        onLivePreviewNeedsRefresh?()
    }

    func deviceChoices(for kind: Source.Kind) -> [DeviceChoice] {
        switch kind {
        case .macScreen: return availableDisplays
        case .iosScreen: return availableIOSDevices
        case .camera: return availableCameras
        case .microphone: return availableMicrophones
        }
    }

    func selectedDeviceID(for kind: Source.Kind) -> String? {
        switch kind {
        case .macScreen: return selectedDisplayID
        case .iosScreen: return selectedIOSDeviceID
        case .camera: return selectedCameraID
        case .microphone: return selectedMicrophoneID
        }
    }

    func selectDevice(id: String, for kind: Source.Kind) {
        let name = deviceChoices(for: kind).first(where: { $0.id == id })?.name
        switch kind {
        case .macScreen: selectedDisplayID = id
        case .iosScreen: selectedIOSDeviceID = id
        case .camera: selectedCameraID = id
        case .microphone: selectedMicrophoneID = id
        }
        if let name {
            sources = sources.map { src in
                guard src.kind == kind else { return src }
                return Source(id: src.id, kind: src.kind, device: name, isSelected: src.isSelected, availability: src.availability)
            }
        }
        onLivePreviewNeedsRefresh?()
    }

    /// 一键切换常用录制预设（录屏 / 人像单轨+口播 / 纯口播）。
    func applyRecordingMode(_ mode: RecordingMode) {
        guard phase == .idle else { return }
        var newlyEnabledPermissions = Set<PermissionKind>()
        for idx in sources.indices {
            let kind = sources[idx].kind
            guard sources[idx].isSelectable else {
                sources[idx].isSelected = false
                continue
            }
            let nextSelected: Bool
            switch mode {
            case .screen:
                switch kind {
                case .macScreen, .microphone: nextSelected = true
                case .iosScreen, .camera: nextSelected = sources[idx].isSelected
                }
            case .cameraOnly:
                nextSelected = (kind == .camera || kind == .microphone)
            case .audioOnly:
                nextSelected = (kind == .microphone)
            case .none:
                nextSelected = false
            }
            if nextSelected && !sources[idx].isSelected {
                newlyEnabledPermissions.insert(kind.requiredPermission)
            }
            sources[idx].isSelected = nextSelected
        }
        for perm in newlyEnabledPermissions where permissions.status(of: perm) == .notDetermined {
            onRequestPermission?(perm)
        }
        onLivePreviewNeedsRefresh?()
    }

    func start() {
        guard phase == .idle else { return }
        phase = .preflight
        guard !selectedSources.isEmpty else {
            bypassDiskSoftWarning = false
            phase = .blocked(.noSourceSelected)
            return
        }
        let missing = missingPermissions
        if let onResolvePermissionsThenStart {
            onResolvePermissionsThenStart(missing)
            return
        }
        if !missing.isEmpty {
            bypassDiskSoftWarning = false
            if let first = missing.first { phase = .blocked(.permissionDenied(first)) }
            return
        }
        completePreflightAndStart()
    }

    func startBypassingDiskWarning() {
        guard case .blocked(.diskInsufficient) = phase, canBypassDiskWarning else { return }
        bypassDiskSoftWarning = true
        phase = .idle
        start()
    }

    func requestPermission(_ kind: PermissionKind) { onRequestPermission?(kind) }
    func refreshPermissions() { onRefreshPermissions?() }

    func completePreflightAndStart() {
        guard phase == .preflight else { return }
        if bypassDiskSoftWarning {
            guard availableDiskBytes >= AppConstants.minimumRecordingDiskBytes else {
                bypassDiskSoftWarning = false
                phase = .blocked(.diskInsufficient(
                    requiredBytes: AppConstants.minimumRecordingDiskBytes,
                    availableBytes: availableDiskBytes
                ))
                return
            }
        } else if availableDiskBytes < requiredDiskBytes {
            phase = .blocked(.diskInsufficient(requiredBytes: requiredDiskBytes, availableBytes: availableDiskBytes))
            return
        }
        recordedDurationUs = 0
        if let onStartRecording { onStartRecording() }
        else { phase = .recording }
    }

    func confirmRecordingStarted() {
        guard phase == .preflight else { return }
        recordedDurationUs = 0
        phase = .recording
        onFloatingHUDNeedsSync?()
    }

    func syncDeviceCatalog(
        displays: [DeviceChoice],
        windows: [WindowDescriptor],
        ios: [DeviceChoice],
        cameras: [DeviceChoice],
        microphones: [DeviceChoice]
    ) {
        availableDisplays = displays
        availableWindows = windows
        availableIOSDevices = ios
        availableCameras = cameras
        availableMicrophones = microphones

        selectedDisplayID = resolveChoice(selectedDisplayID, in: displays)
        selectedIOSDeviceID = resolveChoice(selectedIOSDeviceID, in: ios)
        selectedCameraID = resolveChoice(selectedCameraID, in: cameras)
        selectedMicrophoneID = resolveChoice(selectedMicrophoneID, in: microphones)

        let displayName = displays.first(where: { $0.id == selectedDisplayID })?.name
        let iosName = ios.first(where: { $0.id == selectedIOSDeviceID })?.name
        let camName = cameras.first(where: { $0.id == selectedCameraID })?.name
        let micName = microphones.first(where: { $0.id == selectedMicrophoneID })?.name

        sources = sources.map { src in
            if src.kind == .macScreen, let displayName {
                return Source(id: src.id, kind: .macScreen, device: displayName, isSelected: src.isSelected, availability: src.availability)
            }
            return src
        }
        syncDevices(ios: iosName, camera: camName, microphone: micName)
    }

    private func resolveChoice(_ current: String?, in choices: [DeviceChoice]) -> String? {
        if let current, choices.contains(where: { $0.id == current }) { return current }
        return choices.first?.id
    }

    func syncDevices(ios: String?, camera: String?, microphone: String?) {
        sources = sources.map { src in
            switch src.kind {
            case .macScreen: return src
            case .iosScreen:
                if let ios {
                    let wasUnavailable = !src.isSelectable
                    return Source(id: src.id, kind: .iosScreen, device: ios, isSelected: wasUnavailable ? false : src.isSelected, availability: .available)
                }
                return Source(id: src.id, kind: .iosScreen, device: nil, isSelected: false, availability: .unavailable("未连接已信任 iOS 设备"))
            case .camera:
                if let camera {
                    let wasUnavailable = !src.isSelectable
                    return Source(id: src.id, kind: .camera, device: camera, isSelected: wasUnavailable ? false : src.isSelected, availability: .available)
                }
                return Source(id: src.id, kind: .camera, device: nil, isSelected: false, availability: .unavailable("未检测到摄像头"))
            case .microphone:
                if let microphone {
                    let wasUnavailable = !src.isSelectable
                    return Source(id: src.id, kind: .microphone, device: microphone, isSelected: wasUnavailable ? true : src.isSelected, availability: .available)
                }
                return Source(id: src.id, kind: .microphone, device: nil, isSelected: false, availability: .unavailable("未检测到麦克风"))
            }
        }
    }

    func blockPreflight(_ reason: BlockReason) {
        guard phase == .preflight else { return }
        bypassDiskSoftWarning = false
        phase = .blocked(reason)
        onFloatingHUDNeedsSync?()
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
        bypassDiskSoftWarning = false
        phase = .idle
        recordedDurationUs = 0
        onFloatingHUDNeedsSync?()
    }

    func failWithMessage(_ message: String) {
        bypassDiskSoftWarning = false
        phase = .blocked(.message(message))
        onFloatingHUDNeedsSync?()
    }

    func updateRecordedDuration(_ us: Int64) {
        guard phase.isRecordingOrPaused else { return }
        recordedDurationUs = max(0, us)
    }

    func updateAvailableDiskBytes(_ bytes: Int64) { availableDiskBytes = max(0, bytes) }

    func dismissBlock() {
        guard case .blocked = phase else { return }
        bypassDiskSoftWarning = false
        phase = .idle
        onRefreshPermissions?()
    }
}
