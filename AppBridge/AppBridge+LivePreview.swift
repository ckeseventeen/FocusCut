import Foundation
import CoreGraphics

/// 录前待命实况预监与录制期间悬浮小窗的生命周期协调。
@MainActor
extension AppRuntimeBridge {

    func setRecorderWindowVisible(_ visible: Bool) {
        isRecorderWindowVisible = visible
        if visible {
            refreshHardwareAndPermissions()
        } else {
            stopIdleLivePreviewIfUnused()
        }
    }

    func setMenuBarPopoverVisible(_ visible: Bool) {
        isMenuBarPopoverVisible = visible
        if visible {
            refreshHardwareAndPermissions()
        } else {
            stopIdleLivePreviewIfUnused()
        }
    }

    func refreshIdleLivePreview() {
        guard recorderModel.phase == .idle else { return }
        let shouldRunPreview = isRecorderWindowVisible || isMenuBarPopoverVisible || floatingPreviewHUD.isVisible
        guard shouldRunPreview else {
            stopIdleLivePreviewIfUnused()
            return
        }

        let includeScreen = recorderModel.isMacScreenSelected
            && CapturePermissions.status(of: .screenRecording) == .granted
        let includeCam = recorderModel.isCameraSelected
            && CapturePermissions.status(of: .camera) == .granted

        let scope: CaptureScope
        if let chosenWinID = recorderModel.selectedWindowID,
           let win = availableWindows.first(where: { $0.id == chosenWinID }) {
            scope = .window(windowID: win.id, title: win.title)
        } else {
            let displayID = recorderModel.selectedDisplayID.flatMap { UInt32($0) } ?? availableDisplays.first?.id
            scope = .fullDisplay(displayID: displayID)
        }
        var excluded = Array(recorderModel.excludedWindowIDs)
        if let hudID = floatingPreviewHUD.windowID {
            excluded.append(hudID)
        }

        let camID = recorderModel.selectedCameraID ?? availableCameras.first?.id
        livePreviewRefreshTask?.cancel()
        livePreviewRefreshTask = Task { [weak self] in
            guard let self else { return }

            if includeScreen {
                let snapshot = await ScreenCaptureSource.capturePreviewSnapshot(
                    scope: scope,
                    excludedWindowIDs: excluded
                )
                guard !Task.isCancelled, self.recorderModel.phase == .idle else { return }
                if let snapshot {
                    self.recorderModel.liveScreenPreviewImage = snapshot
                }
            } else {
                self.recorderModel.liveScreenPreviewImage = nil
            }

            guard !Task.isCancelled, self.recorderModel.phase == .idle else { return }
            if includeCam {
                do {
                    try await self.cameraPreviewMonitor.start(deviceID: camID) { [weak self] image in
                        Task { @MainActor [weak self] in
                            guard let self, self.recorderModel.phase == .idle else { return }
                            self.recorderModel.liveCameraPreviewImage = image
                        }
                    }
                } catch {
                    self.recorderModel.liveCameraPreviewImage = nil
                }
            } else {
                await self.cameraPreviewMonitor.stop()
                self.recorderModel.liveCameraPreviewImage = nil
            }
        }
    }

    func stopIdleCameraPreview() async {
        livePreviewRefreshTask?.cancel()
        livePreviewRefreshTask = nil
        await cameraPreviewMonitor.stop()
    }

    func openFloatingHUDWhileIdle() {
        recorderModel.showFloatingPreviewHUD = true
        floatingPreviewHUD.show(model: recorderModel) { [weak self] in
            self?.handleFloatingHUDClosedByUser()
        }
        refreshIdleLivePreview()
    }

    func syncFloatingPreviewHUD(forceShowForRecording: Bool = false) {
        if forceShowForRecording || recorderModel.phase.isActiveSession {
            if recorderModel.showFloatingPreviewHUD {
                floatingPreviewHUD.show(model: recorderModel) { [weak self] in
                    self?.handleFloatingHUDClosedByUser()
                }
            } else {
                floatingPreviewHUD.hide()
            }
        } else if floatingPreviewHUD.isVisible {
            if recorderModel.showFloatingPreviewHUD {
                floatingPreviewHUD.updateLayoutIfVisible(model: recorderModel)
            } else {
                floatingPreviewHUD.hide()
            }
        }
    }

    func hideFloatingHUDOnRecordingEnd() {
        floatingPreviewHUD.hide()
        if !isRecorderWindowVisible && !isMenuBarPopoverVisible {
            recorderModel.clearLivePreviews()
        } else {
            refreshIdleLivePreview()
        }
    }

    private func handleFloatingHUDClosedByUser() {
        recorderModel.showFloatingPreviewHUD = false
        floatingPreviewHUD.hide()
        stopIdleLivePreviewIfUnused()
    }

    private func stopIdleLivePreviewIfUnused() {
        guard recorderModel.phase == .idle else { return }
        guard !isRecorderWindowVisible && !isMenuBarPopoverVisible && !floatingPreviewHUD.isVisible else { return }
        livePreviewRefreshTask?.cancel()
        livePreviewRefreshTask = nil
        recorderModel.clearLivePreviews()
        Task {
            await cameraPreviewMonitor.stop()
        }
    }
}
