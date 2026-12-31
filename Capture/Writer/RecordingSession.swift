import Foundation
import AVFoundation
import os
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 多源分轨采集会话协调器（D6 / D12 / D14）。
public actor RecordingSession {

    public enum SessionError: Error, LocalizedError, Sendable {
        case alreadyActive
        case notRecording
        case noTracksSelected
        case diskInsufficient(DiskPreflightReport)
        case mouseEventWriteFailed(String)

        public var errorDescription: String? {
            switch self {
            case .alreadyActive:
                return "已有录制会话正在进行中"
            case .notRecording:
                return "当前没有正在进行的录制会话"
            case .noTracksSelected:
                return "至少需要选择一条有效采集轨道"
            case .diskInsufficient(let report):
                let needGB = String(format: "%.1f", Double(report.requiredBytes) / 1_000_000_000)
                let availGB = String(format: "%.1f", Double(report.availableBytes) / 1_000_000_000)
                return "磁盘空间不足：需要 \(needGB) GB，可用 \(availGB) GB"
            case .mouseEventWriteFailed(let detail):
                return "鼠标与按键事件未能完整写入：\(detail)；工程已保留为未完成状态，请检查磁盘后恢复"
            }
        }
    }

    private struct ActiveSources {
        var screen: ScreenCaptureSource?
        var ios: IOSScreenCaptureSource?
        var camera: CameraCaptureSource?
        var mic: MicrophoneCaptureSource?
        var mouseTap: MouseKeyEventTap?
    }

    private struct ActiveContext {
        let package: ProjectPackage
        var project: Project
        let sessionStartHostUs: Int64
        var accumulatedPauseUs: Int64 = 0
        var pauseStartHostUs: Int64?
        var sources: ActiveSources
    }

    /// 显式状态机，防止 actor 重入双开或双重收尾。
    private enum SessionState {
        case idle
        case starting
        case recording(ActiveContext)
        case paused(ActiveContext)
        case finalizing
    }

    private static let logger = Logger(subsystem: "local.focuscut.capture", category: "RecordingSession")
    private var state: SessionState = .idle

    public init() {}

    /// 启动分轨录制：先占住 `.starting` 状态再做磁盘预检，随后原子写入 `project.json`（`state: .recording`）。
    public func start(
        _ request: RecordingRequest,
        onStopShortcut: @escaping @Sendable () -> Void,
        onScreenPreviewFrame: (@Sendable (CGImage) -> Void)? = nil,
        onCameraPreviewFrame: (@Sendable (CGImage) -> Void)? = nil
    ) async throws -> Project {
        guard case .idle = state else { throw SessionError.alreadyActive }
        state = .starting

        var sources = ActiveSources()
        do {
            let effectiveIncludeIOS = request.includeIOSScreen && request.configuration.captureIOSDeviceID != nil
            var selectedTypes = Set<TrackType>()
            if request.includeMacScreen { selectedTypes.insert(.macScreen) }
            if effectiveIncludeIOS { selectedTypes.insert(.iosScreen) }
            if request.includeCamera { selectedTypes.insert(.camera) }
            if request.includeMicrophone { selectedTypes.insert(.microphone) }
            guard !selectedTypes.isEmpty else { throw SessionError.noTracksSelected }

            let diskReport = DiskPreflight.check(
                trackTypes: selectedTypes,
                destinationRoot: request.packageRoot,
                durationMinutes: request.preflightDurationMinutes
            )
            if request.bypassDiskSoftWarning {
                guard diskReport.availableBytes >= AppConstants.minimumRecordingDiskBytes else {
                    throw SessionError.diskInsufficient(DiskPreflightReport(
                        estimatedMinutes: 1,
                        bytesPerMinute: diskReport.bytesPerMinute,
                        requiredBytes: AppConstants.minimumRecordingDiskBytes,
                        availableBytes: diskReport.availableBytes
                    ))
                }
            } else {
                guard diskReport.isSufficient else {
                    throw SessionError.diskInsufficient(diskReport)
                }
            }

            let package = ProjectPackage(root: request.packageRoot)
            let manager = FileManager.default
            for dir in [package.mediaDirectory, package.dataDirectory, package.historyDirectory, package.derivedDirectory] {
                try manager.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            let initialTracks = buildInitialTracks(request, includeIOS: effectiveIncludeIOS)
            let formatter = ISO8601DateFormatter()
            let initialStyle = Self.resolveInitialStyle(request: request, effectiveIncludeIOS: effectiveIncludeIOS)
            let initialProject = Project(
                schemaVersion: AppConstants.schemaVersion,
                createdAt: formatter.string(from: Date()),
                state: .recording,
                canvas: request.configuration.canvas,
                style: initialStyle,
                tracks: initialTracks,
                sourceDurationUs: 0
            )

            // D6：采集启动前先原子落盘 project.json（state = recording）。
            try package.writeJSON(initialProject, to: package.projectJSON)

            let hostStart = CaptureClock.hostNowUs()
            var captureRect = CGRect(x: 0, y: 0, width: 1920, height: 1080)

            if request.includeMacScreen {
                let screen = ScreenCaptureSource(sessionStartHostUs: hostStart)
                captureRect = try await screen.start(
                    outputURL: package.mediaDirectory.appendingPathComponent("mac_screen.mov"),
                    configuration: request.configuration,
                    onPreviewFrame: onScreenPreviewFrame
                )
                sources.screen = screen
            }
            if effectiveIncludeIOS, let iosID = request.configuration.captureIOSDeviceID {
                let ios = IOSScreenCaptureSource(sessionStartHostUs: hostStart)
                try await ios.start(
                    deviceID: iosID,
                    outputURL: package.mediaDirectory.appendingPathComponent("ios_screen.mov"),
                    fps: request.configuration.canvas.fps
                )
                sources.ios = ios
            }
            if request.includeCamera {
                let cam = CameraCaptureSource(sessionStartHostUs: hostStart)
                try await cam.start(
                    deviceID: request.configuration.captureCameraID,
                    outputURL: package.mediaDirectory.appendingPathComponent("camera.mov"),
                    fps: request.configuration.canvas.fps,
                    onPreviewFrame: onCameraPreviewFrame
                )
                sources.camera = cam
            }
            if request.includeMicrophone {
                let mic = MicrophoneCaptureSource(sessionStartHostUs: hostStart)
                try await mic.start(
                    deviceID: request.configuration.captureMicrophoneID,
                    outputURL: package.mediaDirectory.appendingPathComponent("mic.wav")
                )
                sources.mic = mic
            }

            let tap = try MouseKeyEventTap(
                outputURL: package.mouseEventsJSONL,
                sessionStartHostUs: hostStart,
                captureRect: captureRect,
                recordKeystrokes: request.configuration.recordKeystrokes,
                onStopShortcut: onStopShortcut
            )
            _ = tap.start()
            sources.mouseTap = tap

            let context = ActiveContext(
                package: package,
                project: initialProject,
                sessionStartHostUs: hostStart,
                sources: sources
            )
            self.state = .recording(context)
            return initialProject
        } catch {
            _ = await stopAllSources(sources)
            self.state = .idle
            throw error
        }
    }

    public func pause() async {
        guard case .recording(var context) = state else { return }
        context.pauseStartHostUs = CaptureClock.hostNowUs()
        self.state = .paused(context)
        await context.sources.screen?.pause()
        await context.sources.ios?.pause()
        await context.sources.camera?.pause()
        await context.sources.mic?.pause()
        context.sources.mouseTap?.pause()
    }

    public func resume() async {
        guard case .paused(var context) = state else { return }
        if let pausedAt = context.pauseStartHostUs {
            context.accumulatedPauseUs += max(0, CaptureClock.hostNowUs() - pausedAt)
        }
        context.pauseStartHostUs = nil
        self.state = .recording(context)
        await context.sources.screen?.resume()
        await context.sources.ios?.resume()
        await context.sources.camera?.resume()
        await context.sources.mic?.resume()
        context.sources.mouseTap?.resume()
    }

    /// 停止录制并进入 Finalizing 收尾：确保所有硬件轨道必定释放，并在完成后回到 `.idle`。
    public func stop() async throws -> Project {
        var context: ActiveContext
        switch state {
        case .recording(let ctx), .paused(let ctx):
            context = ctx
        case .idle, .starting, .finalizing:
            throw SessionError.notRecording
        }

        // 先同步进入 finalizing，阻止并发 stop() 重入，并用 defer 保证无论成功或失败都回到 idle。
        self.state = .finalizing
        defer { self.state = .idle }

        let package = context.package
        var project = context.project

        // 先记录真实停录时刻，避免后续各轨 finishWriting 刷盘耗时虚增 sourceDurationUs。
        let stopHostUs = CaptureClock.hostNowUs()
        let (offsets, stopError) = await stopAllSources(context.sources)

        project.state = .finalizing
        try package.writeJSON(project, to: package.projectJSON)

        if let stopError {
            throw stopError
        }

        if let pausedAt = context.pauseStartHostUs {
            context.accumulatedPauseUs += max(0, stopHostUs - pausedAt)
        }
        let elapsedUs = max(1_000_000, (stopHostUs - context.sessionStartHostUs) - context.accumulatedPauseUs)

        for idx in project.tracks.indices {
            let tid = project.tracks[idx].id
            if let off = offsets[tid] {
                project.tracks[idx].startOffsetUs = off
            }
        }

        let measuredDurationUs = await CrashRecovery.measureMediaDurationUs(in: package, tracks: project.tracks)
        project.sourceDurationUs = max(elapsedUs, measuredDurationUs)

        let events: [MouseEvent]
        do {
            let (sanitized, dropped) = try CrashRecovery.sanitizeMouseEvents(in: package)
            if dropped > 0 {
                Self.logger.warning("收尾时清理了 \(dropped) 行损坏鼠标事件记录")
            }
            events = sanitized
        } catch {
            Self.logger.error("读取鼠标事件失败：\(error.localizedDescription, privacy: .public)")
            throw error
        }

        let hasScreenTrack = project.tracks.contains { $0.type == .macScreen || $0.type == .iosScreen }
        let hasIOSOnly = project.tracks.contains { $0.type == .iosScreen }
            && !project.tracks.contains { $0.type == .macScreen }
        let defaultLayout: Layout = hasIOSOnly ? .iosShowcase : .macWithPip
        let keepSeg = Segment(
            id: "seg_0001",
            sourceStartUs: 0,
            sourceEndUs: project.sourceDurationUs,
            status: .keep,
            reason: "原始录制完整片段",
            layout: defaultLayout,
            audioFadeUs: AppConstants.audioCrossfadeUs
        )
        let zooms: [Zoom] = hasScreenTrack
            ? ZoomClusterer.generateZooms(
                from: events,
                sourceDurationUs: project.sourceDurationUs,
                keepRanges: [keepSeg.range]
            )
            : []
        let initialTimeline = Timeline(
            schemaVersion: AppConstants.schemaVersion,
            segments: [keepSeg],
            zooms: zooms
        )

        let snapshotStore = TimelineSnapshotStore(package: package)
        try snapshotStore.commit(initialTimeline, sourceDurationUs: project.sourceDurationUs)

        // D4：采集结束记录 media/ 文件 SHA-256 指纹。
        _ = try MediaIntegrity.recordChecksums(in: package)

        project.state = .ready
        try package.writeJSON(project, to: package.projectJSON)
        return project
    }

    public func currentRecordedDurationUs() -> Int64 {
        let context: ActiveContext
        switch state {
        case .recording(let ctx), .paused(let ctx):
            context = ctx
        case .idle, .starting, .finalizing:
            return 0
        }
        let now = CaptureClock.hostNowUs()
        let currentPause = context.pauseStartHostUs.map { max(0, now - $0) } ?? 0
        return max(0, (now - context.sessionStartHostUs) - context.accumulatedPauseUs - currentPause)
    }

    // MARK: - 私有辅助

    /// 解析初始工程样式：若未启用 iOS 屏幕采集，强制关闭 `iosBezelEnabled`（即便调用方传入了自定义 `initialStyle`）。
    public static func resolveInitialStyle(request: RecordingRequest, effectiveIncludeIOS: Bool) -> Style {
        if var custom = request.initialStyle {
            if !effectiveIncludeIOS {
                custom.iosBezelEnabled = false
            }
            return custom
        }
        let hasScreenTrack = request.includeMacScreen || effectiveIncludeIOS
        return Style(
            wallpaper: "gradient_midnight",
            paddingPx: 64,
            cornerRadiusPx: 20,
            portraitMode: request.includeCamera ? "blur_background" : "off",
            iosBezelEnabled: effectiveIncludeIOS,
            cursorEnabled: hasScreenTrack && request.configuration.hideSystemCursor,
            clickEffectEnabled: hasScreenTrack && request.configuration.hideSystemCursor,
            keystrokeOverlayEnabled: hasScreenTrack && request.configuration.recordKeystrokes && request.configuration.hideSystemCursor
        )
    }

    private func buildInitialTracks(_ request: RecordingRequest, includeIOS: Bool) -> [Track] {
        var tracks: [Track] = []
        if request.includeMacScreen {
            tracks.append(Track(id: "t_mac", type: .macScreen, file: "media/mac_screen.mov", startOffsetUs: 0))
        }
        if includeIOS {
            tracks.append(Track(id: "t_ios", type: .iosScreen, device: "iOS Device", file: "media/ios_screen.mov", startOffsetUs: 0))
        }
        if request.includeCamera {
            tracks.append(Track(id: "t_cam", type: .camera, device: "Camera", file: "media/camera.mov", startOffsetUs: 0))
        }
        if request.includeMicrophone {
            tracks.append(Track(id: "t_mic", type: .microphone, device: "Microphone", file: "media/mic.wav", startOffsetUs: 0))
        }
        return tracks
    }

    private func stopAllSources(_ sources: ActiveSources) async -> ([String: Int64], Error?) {
        var offsets: [String: Int64] = [:]
        var firstError: Error?

        func record(_ label: String, _ error: Error) {
            Self.logger.error("停止\(label)失败：\(error.localizedDescription, privacy: .public)")
            if firstError == nil { firstError = error }
        }

        if let tap = sources.mouseTap {
            await tap.stop()
            if let writeErr = tap.lastWriteError {
                record("鼠标事件流", SessionError.mouseEventWriteFailed(writeErr))
            }
        }
        if let screen = sources.screen {
            do { offsets["t_mac"] = try await screen.stop() } catch { record("Mac 屏幕采集", error) }
        }
        if let ios = sources.ios {
            do { offsets["t_ios"] = try await ios.stop() } catch { record("iOS 屏幕采集", error) }
        }
        if let camera = sources.camera {
            do { offsets["t_cam"] = try await camera.stop() } catch { record("摄像头采集", error) }
        }
        if let mic = sources.mic {
            do { offsets["t_mic"] = try await mic.stop() } catch { record("麦克风采集", error) }
        }
        return (offsets, firstError)
    }
}
