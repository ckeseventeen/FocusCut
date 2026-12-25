import Foundation

extension AppRuntimeBridge {

    // MARK: - 采集控制

    func bindRecorderCallbacks() {
        recorderModel.onStartRecording = { [weak self] in
            self?.beginRealRecording()
        }
        recorderModel.onPauseRecording = { [weak self] in
            guard let self else { return }
            self.pauseTeleprompterForRecording()
            Task { await self.recordingSession.pause() }
        }
        recorderModel.onResumeRecording = { [weak self] in
            guard let self else { return }
            self.resumeTeleprompterForRecording()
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
        recorderModel.onLivePreviewNeedsRefresh = { [weak self] in
            self?.refreshIdleLivePreview()
        }
        recorderModel.onFloatingHUDNeedsSync = { [weak self] in
            self?.syncFloatingPreviewHUD()
        }
        recorderModel.onOpenFloatingHUDRequested = { [weak self] in
            self?.openFloatingHUDWhileIdle()
        }
    }

    func beginRealRecording() {
        previewAudioPlayer.pause()
        syncFloatingPreviewHUD(forceShowForRecording: true)

        let selectedKinds = Set(recorderModel.selectedSources.map(\.kind))
        let rootURL = uniqueRecordingPackageURL(draftName: recorderModel.projectNameDraft)

        let displayID = recorderModel.selectedDisplayID.flatMap { UInt32($0) } ?? availableDisplays.first?.id
        let iosID = recorderModel.selectedIOSDeviceID ?? availableIOSDevices.first?.id
        let camID = recorderModel.selectedCameraID ?? availableCameras.first?.id
        let micID = recorderModel.selectedMicrophoneID ?? availableMicrophones.first?.id

        let scope: CaptureScope
        if let chosenWinID = recorderModel.selectedWindowID,
           let win = availableWindows.first(where: { $0.id == chosenWinID }) {
            scope = .window(windowID: win.id, title: win.title)
        } else {
            scope = .fullDisplay(displayID: displayID)
        }

        // 未授辅助功能权限时不隐藏系统原生光标，防止画面上丢失鼠标指针。
        let hasAccessibility = CapturePermissions.status(of: .accessibility) == .granted
        var excluded = Array(recorderModel.excludedWindowIDs)
        if let hudID = floatingPreviewHUD.windowID {
            excluded.append(hudID)
        }
        if teleprompterModel.isEnabled {
            syncTeleprompterHUD()
            if let prompterID = teleprompterHUD.windowID {
                excluded.append(prompterID)
            }
        }

        let includeMacScreen = selectedKinds.contains(.macScreen)
        let includeCamera = selectedKinds.contains(.camera)
        let includeIOS = selectedKinds.contains(.iosScreen) && iosID != nil
        let includeScreen = includeMacScreen || includeIOS

        let config = CaptureConfiguration(
            scope: scope,
            excludedWindowIDs: excluded,
            hideSystemCursor: includeMacScreen && hasAccessibility,
            captureSystemAudio: includeMacScreen && recorderModel.captureSystemAudio,
            captureIOSDeviceID: iosID,
            captureCameraID: camID,
            captureMicrophoneID: micID,
            recordKeystrokes: includeMacScreen && hasAccessibility,
            canvas: recorderModel.recordingQuality.canvas
        )

        let initialStyle = recorderModel.buildInitialStyle(
            includeScreen: includeScreen,
            includeCamera: includeCamera,
            includeIOS: includeIOS,
            hideSystemCursor: hasAccessibility,
            recordKeystrokes: hasAccessibility
        )

        let request = RecordingRequest(
            packageRoot: rootURL,
            configuration: config,
            includeMacScreen: includeMacScreen,
            includeIOSScreen: includeIOS,
            includeCamera: includeCamera,
            includeMicrophone: selectedKinds.contains(.microphone),
            preflightDurationMinutes: recorderModel.preflightDurationMinutes,
            bypassDiskSoftWarning: recorderModel.bypassDiskSoftWarning,
            initialStyle: initialStyle
        )

        startRecordingTask = Task { [weak self] () -> ProjectPackage? in
            guard let self else { return nil }
            await self.stopIdleCameraPreview()
            do {
                _ = try await self.recordingSession.start(
                    request,
                    onStopShortcut: { [weak self] in
                        Task { @MainActor in
                            self?.recorderModel.stop()
                        }
                    },
                    onScreenPreviewFrame: { [weak self] image in
                        Task { @MainActor [weak self] in
                            self?.recorderModel.liveScreenPreviewImage = image
                        }
                    },
                    onCameraPreviewFrame: { [weak self] image in
                        Task { @MainActor [weak self] in
                            self?.recorderModel.liveCameraPreviewImage = image
                        }
                    }
                )
                let pkg = ProjectPackage(root: rootURL)
                self.recordingPackage = pkg
                self.recorderModel.confirmRecordingStarted()
                self.syncFloatingPreviewHUD(forceShowForRecording: true)
                self.startTeleprompterForRecording()
                self.startDurationTicker()
                return pkg
            } catch {
                self.recordingPackage = nil
                self.pauseTeleprompterForRecording()
                self.recorderModel.failWithMessage("启动录制失败：\(error.localizedDescription)")
                self.hideFloatingHUDOnRecordingEnd()
                return nil
            }
        }
    }

    func finishRealRecording() {
        durationTimerTask?.cancel()
        durationTimerTask = nil

        let pendingStart = startRecordingTask
        let shouldAutoTranscribe = recorderModel.autoTranscribeAfterRecording
        Task { [weak self] in
            guard let self else { return }
            let startedPkg = await pendingStart?.value
            let targetRoot = (startedPkg ?? self.recordingPackage)?.root
            self.startRecordingTask = nil
            do {
                let finishedProject = try await self.recordingSession.stop()
                let endUs = finishedProject.sourceDurationUs
                self.stopAndPersistTeleprompter(into: targetRoot.map(ProjectPackage.init(root:)), endUs: endUs)
                self.recordingPackage = nil
                self.recorderModel.finishFinalizing()
                self.recorderModel.projectNameDraft = ""
                self.hideFloatingHUDOnRecordingEnd()
                self.refreshProjectList()
                if let targetRoot {
                    let hasMic = finishedProject.tracks.contains { $0.type == .microphone }
                    self.openProject(at: targetRoot, autoTranscribe: shouldAutoTranscribe && hasMic)
                }
            } catch {
                self.recordingPackage = nil
                self.recorderModel.finishFinalizing()
                self.hideFloatingHUDOnRecordingEnd()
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

    func syncRecorderDeviceCatalog() {
        let displays = availableDisplays.map { DeviceChoice(id: String($0.id), name: $0.title) }
        let ios = availableIOSDevices.map { DeviceChoice(id: $0.id, name: $0.name) }
        let cams = availableCameras.map { DeviceChoice(id: $0.id, name: $0.name) }
        let mics = availableMicrophones.map { DeviceChoice(id: $0.id, name: $0.name) }
        recorderModel.syncDeviceCatalog(
            displays: displays,
            windows: availableWindows,
            ios: ios,
            cameras: cams,
            microphones: mics
        )
        refreshIdleLivePreview()
    }

    private func uniqueRecordingPackageURL(draftName: String) -> URL {
        let cleaned = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>"))
            .joined(separator: "_")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let stamp = formatter.string(from: Date())
        let baseName = cleaned.isEmpty ? stamp : "\(stamp)_\(cleaned)"
        var url = workspaceDirectory.appendingPathComponent("\(baseName).focuscut", isDirectory: true)
        var idx = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = workspaceDirectory.appendingPathComponent("\(baseName)_\(idx).focuscut", isDirectory: true)
            idx += 1
        }
        return url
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
