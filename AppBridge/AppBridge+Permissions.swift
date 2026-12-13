import Foundation
import AppKit

@MainActor
extension AppRuntimeBridge {

    // MARK: - 权限与设备实时同步

    func startPermissionNotificationObserver() {
        guard !didInstallActivationObserver else { return }
        didInstallActivationObserver = true

        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshHardwareAndPermissions()
            }
        }
    }

    func refreshHardwareAndPermissions() {
        syncPermissionSnapshot()
        recorderModel.updateAvailableDiskBytes(DiskPreflight.availableBytes(at: workspaceDirectory))

        applyAVDevices(
            ios: IOSScreenCaptureSource.availableDevices(),
            cameras: CameraCaptureSource.availableCameras(),
            microphones: MicrophoneCaptureSource.availableMicrophones()
        )

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let catalog = try await ScreenCaptureSource.availableCatalog()
                self.applyCatalog(displays: catalog.displays, windows: catalog.windows)
                self.recorderModel.permissions.set(.granted, for: .screenRecording)
            } catch {
                let current = self.recorderModel.permissions.status(of: .screenRecording)
                if current != .notDetermined && CapturePermissions.status(of: .screenRecording) != .granted {
                    self.recorderModel.permissions.set(.denied, for: .screenRecording)
                }
            }
        }
    }

    func requestPermission(_ kind: PermissionKind) {
        let mapped = Self.capturePermissionKind(kind)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let state = await CapturePermissions.request(mapped)
            let uiState = Self.mapState(state)
            self.recorderModel.permissions.set(uiState, for: kind)

            if kind == .screenRecording && uiState == .granted {
                if let catalog = try? await ScreenCaptureSource.availableCatalog() {
                    self.applyCatalog(displays: catalog.displays, windows: catalog.windows)
                }
            } else if uiState == .denied {
                CapturePermissions.openSystemSettings(for: mapped)
            }
        }
    }

    /// 点击「开始录制」遇到未授权项时，先核验真实权限，再按序触发系统弹窗并最终决定开录或阻断说明。
    func resolvePermissionsAndStart(_ initialMissing: [PermissionKind]) {
        Task { @MainActor [weak self] in
            guard let self else { return }

            let previousScreenStatus = self.recorderModel.permissions.status(of: .screenRecording)
            self.syncPermissionSnapshot()

            let scState = await CapturePermissions.verifyScreenCaptureAccess()
            if scState == .granted {
                self.recorderModel.permissions.set(.granted, for: .screenRecording)
            } else if previousScreenStatus == .notDetermined && !initialMissing.contains(.screenRecording) {
                self.recorderModel.permissions.set(.notDetermined, for: .screenRecording)
            } else if previousScreenStatus != .notDetermined {
                self.recorderModel.permissions.set(.denied, for: .screenRecording)
            }

            let pendingKinds = self.recorderModel.missingPermissions
            for kind in pendingKinds {
                if self.recorderModel.permissions.status(of: kind) == .notDetermined {
                    let state = await CapturePermissions.request(Self.capturePermissionKind(kind))
                    self.recorderModel.permissions.set(Self.mapState(state), for: kind)
                }
            }

            // 辅助功能只影响点击/按键事件与自动缩放，拒绝后仍允许录屏并保留手动剪辑。
            let needsEventCapture = self.recorderModel.selectedSources.contains { $0.kind == .macScreen }
            if needsEventCapture,
               self.recorderModel.permissions.status(of: .accessibility) == .notDetermined {
                let state = await CapturePermissions.request(.accessibility)
                self.recorderModel.permissions.set(Self.mapState(state), for: .accessibility)
            }

            if self.recorderModel.permissions.status(of: .screenRecording) == .granted,
               self.availableDisplays.isEmpty,
               let catalog = try? await ScreenCaptureSource.availableCatalog() {
                self.applyCatalog(displays: catalog.displays, windows: catalog.windows)
            }

            let remaining = self.recorderModel.missingPermissions
            guard remaining.isEmpty else {
                if let first = remaining.first {
                    if first == .screenRecording {
                        self.recorderModel.blockPreflight(.message(
                            "屏幕录制权限尚未生效：请在「系统设置 → 隐私与安全性 → 录屏与系统录音」勾选 FocusCut（重装后请先点减号删除旧条目再重加），然后完全退出并重启应用。"
                        ))
                    } else {
                        self.recorderModel.blockPreflight(.permissionDenied(first))
                    }
                }
                return
            }

            self.recorderModel.completePreflightAndStart()
        }
    }

    func syncPermissionSnapshot() {
        for (kind, status) in Self.mappedPermissions() {
            recorderModel.permissions.set(status, for: kind)
        }
    }

    // MARK: - 权限枚举映射

    static func mappedPermissions() -> [PermissionKind: PermissionStatus] {
        var result: [PermissionKind: PermissionStatus] = [:]
        for (k, v) in CapturePermissions.currentSnapshot() {
            let uiKind: PermissionKind = switch k {
            case .screenRecording: .screenRecording
            case .camera: .camera
            case .microphone: .microphone
            case .accessibility: .accessibility
            }
            result[uiKind] = mapState(v)
        }
        return result
    }

    static func capturePermissionKind(_ kind: PermissionKind) -> CapturePermissionKind {
        switch kind {
        case .screenRecording: return .screenRecording
        case .camera: return .camera
        case .microphone: return .microphone
        case .accessibility: return .accessibility
        }
    }

    static func mapState(_ state: CapturePermissionState) -> PermissionStatus {
        switch state {
        case .notDetermined: return .notDetermined
        case .granted: return .granted
        case .denied: return .denied
        }
    }
}
