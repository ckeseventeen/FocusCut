import Foundation

extension AppRuntimeBridge {

    // MARK: - 采集控制

    func bindRecorderCallbacks() {
        recorderModel.onStartRecording = { [weak self] in
            self?.beginRealRecording()
        }
        recorderModel.onPauseRecording = { [weak self] in
            guard let self else { return }
            Task { await self.recordingSession.pause() }
        }
        recorderModel.onResumeRecording = { [weak self] in
            guard let self else { return }
            Task { await self.recordingSession.resume() }
        }
        recorderModel.onStopRecording = { [weak self] in
            self?.finishRealRecording()
        }
        recorderModel.onRequestPermission = { [weak self] kind in
            self?.requestPermission(kind)
        }
        recorderModel.onRefreshPermissions = { [weak self] in
            self?.refreshHardwareAndPermissions()
        }
        recorderModel.onResolvePermissionsThenStart = { [weak self] missing in
            self?.resolvePermissionsAndStart(missing)
        }
    }

    func beginRealRecording() {
        let selectedKinds = Set(recorderModel.selectedSources.map(\.kind))
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let folderName = "\(formatter.string(from: Date()))_Demo.focuscut"
        let rootURL = workspaceDirectory.appendingPathComponent(folderName, isDirectory: true)

        let iosID = availableIOSDevices.first?.id
        let camID = availableCameras.first?.id
        let micID = availableMicrophones.first?.id

        let scope: CaptureScope
        if let chosenWinID = recorderModel.selectedWindowID,
           let win = availableWindows.first(where: { $0.id == chosenWinID }) {
            scope = .window(windowID: win.id, title: win.title)
        } else {
            scope = .fullDisplay(displayID: availableDisplays.first?.id)
        }

        let config = CaptureConfiguration(
            scope: scope,
            excludedWindowIDs: Array(recorderModel.excludedWindowIDs),
            hideSystemCursor: true,
            captureSystemAudio: true,
            captureIOSDeviceID: iosID,
            captureCameraID: camID,
            captureMicrophoneID: micID,
            recordKeystrokes: true,
            canvas: Canvas(width: 3840, height: 2160, fps: AppConstants.defaultFrameRate)
        )

        let request = RecordingRequest(
            packageRoot: rootURL,
            configuration: config,
            includeMacScreen: selectedKinds.contains(.macScreen),
            includeIOSScreen: selectedKinds.contains(.iosScreen) && iosID != nil,
            includeCamera: selectedKinds.contains(.camera),
            includeMicrophone: selectedKinds.contains(.microphone)
        )

        startRecordingTask = Task { [weak self] () -> ProjectPackage? in
            guard let self else { return nil }
            do {
                _ = try await self.recordingSession.start(request) { [weak self] in
                    Task { @MainActor in
                        self?.recorderModel.stop()
                    }
                }
                let pkg = ProjectPackage(root: rootURL)
                self.recordingPackage = pkg
                self.recorderModel.confirmRecordingStarted()
                self.startDurationTicker()
                return pkg
            } catch {
                self.recordingPackage = nil
                self.recorderModel.failWithMessage("启动录制失败：\(error.localizedDescription)")
                return nil
            }
        }
    }

    func finishRealRecording() {
        durationTimerTask?.cancel()
        durationTimerTask = nil

        let pendingStart = startRecordingTask
        Task { [weak self] in
            guard let self else { return }
            let startedPkg = await pendingStart?.value
            let targetRoot = (startedPkg ?? self.recordingPackage)?.root
            self.startRecordingTask = nil
            do {
                _ = try await self.recordingSession.stop()
                self.recordingPackage = nil
                self.recorderModel.finishFinalizing()
                self.refreshProjectList()
                if let targetRoot {
                    self.openProject(at: targetRoot)
                }
            } catch {
                self.recordingPackage = nil
                self.recorderModel.finishFinalizing()
                self.recorderModel.failWithMessage("收尾保存失败：\(error.localizedDescription)")
            }
        }
    }

    func startDurationTicker() {
        durationTimerTask?.cancel()
        durationTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled else { break }
                let us = await self.recordingSession.currentRecordedDurationUs()
                self.recorderModel.updateRecordedDuration(us)
            }
        }
    }

    static func discoverSources() -> [RecorderModel.Source] {
        let ios = IOSScreenCaptureSource.availableDevices()
        let cams = CameraCaptureSource.availableCameras()
        let mics = MicrophoneCaptureSource.availableMicrophones()

        return [
            RecorderModel.Source(
                id: "src_mac", kind: .macScreen, device: "主显示器",
                isSelected: true, availability: .available
            ),
            RecorderModel.Source(
                id: "src_ios",
                kind: .iosScreen,
                device: ios.first?.name,
                isSelected: !ios.isEmpty,
                availability: ios.isEmpty ? .unavailable("未连接已信任 iOS 设备") : .available
            ),
            RecorderModel.Source(
                id: "src_cam",
                kind: .camera,
                device: cams.first?.name,
                isSelected: !cams.isEmpty,
                availability: cams.isEmpty ? .unavailable("未检测到摄像头") : .available
            ),
            RecorderModel.Source(
                id: "src_mic",
                kind: .microphone,
                device: mics.first?.name,
                isSelected: !mics.isEmpty,
                availability: mics.isEmpty ? .unavailable("未检测到麦克风") : .available
            )
        ]
    }
}
