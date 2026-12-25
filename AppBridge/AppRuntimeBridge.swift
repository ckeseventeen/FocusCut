import Foundation
import AppKit
import CoreGraphics

/// App 运行时桥接层（把 Capture / Render / AI 与 UI 解耦，确保 UI/ 零底层音视频 framework import）。
@MainActor
@Observable
final class AppRuntimeBridge {

    private(set) var workspaceDirectory: URL
    let persistsWorkspacePreference: Bool
    let recorderModel: RecorderModel
    let projectListModel: ProjectListModel
    let llmSettingsModel: LLMSettingsModel
    private(set) var editorModel: EditorModel
    private(set) var exportModel: ExportModel
    private(set) var editorOpenRequestCount: Int = 0
    private(set) var exportSheetRequestCount: Int = 0
    private(set) var availableWindows: [WindowDescriptor] = []
    private(set) var availableDisplays: [DisplayDescriptor] = []
    private(set) var availableIOSDevices: [IOSDeviceDescriptor] = []
    private(set) var availableCameras: [AVDeviceDescriptor] = []
    private(set) var availableMicrophones: [AVDeviceDescriptor] = []

    var onRequestOpenEditorWindow: (() -> Void)?

    let recordingSession = RecordingSession()
    let cameraPreviewMonitor = CameraPreviewMonitor()
    let floatingPreviewHUD = FloatingPreviewHUDController()
    let teleprompterModel = TeleprompterModel()
    let proposalReviewModel = ProposalReviewModel()
    let teleprompterHUD = TeleprompterHUDController()
    let livePrompterSpeech = LivePrompterSpeechEngine()
    var teleprompterAutoScrollTask: Task<Void, Never>?
    var isRecorderWindowVisible: Bool = false
    var isMenuBarPopoverVisible: Bool = false
    var livePreviewRefreshTask: Task<Void, Never>?
    var durationTimerTask: Task<Void, Never>?
    var startRecordingTask: Task<ProjectPackage?, Never>?
    var recordingPackage: ProjectPackage?

    var editingPackage: ProjectPackage?
    var exportTask: Task<Void, Never>?
    var transcriptionTask: Task<Void, Never>?
    var llmRoughCutTask: Task<Void, Never>?
    var openProjectTask: Task<Void, Never>?
    var importTask: Task<Void, Never>?

    var exportGeneration: UInt64 = 0
    var transcriptionGeneration: UInt64 = 0
    var llmRoughCutGeneration: UInt64 = 0

    let previewWorker = PreviewRenderWorker()
    let previewAudioPlayer = PreviewAudioPlayer()
    var previewRenderTask: Task<Void, Never>?
    var pendingPreviewRequest: PreviewRenderRequest?
    var previewGeneration: UInt64 = 0
    var isPreviewMuted: Bool = false

    var didInstallActivationObserver = false

    static func defaultWorkspaceDirectory() -> URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return movies.appendingPathComponent("FocusCut", isDirectory: true).standardizedFileURL
    }

    init(workspaceDirectory: URL? = nil) {
        self.persistsWorkspacePreference = (workspaceDirectory == nil)
        let resolvedRoot: URL
        if let explicit = workspaceDirectory {
            resolvedRoot = explicit.standardizedFileURL
        } else if let stored = UserDefaults.standard.string(forKey: AppConstants.workspaceDirectoryDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
                  !stored.isEmpty {
            resolvedRoot = URL(fileURLWithPath: stored, isDirectory: true).standardizedFileURL
        } else {
            resolvedRoot = Self.defaultWorkspaceDirectory()
        }

        let ensuredRoot: URL
        do {
            try FileManager.default.createDirectory(at: resolvedRoot, withIntermediateDirectories: true)
            ensuredRoot = resolvedRoot
        } catch {
            let fallback = Self.defaultWorkspaceDirectory()
            try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
            ensuredRoot = fallback
        }

        self.workspaceDirectory = ensuredRoot

        let permStore = PermissionStore(statuses: Self.mappedPermissions())
        let freeBytes = DiskPreflight.availableBytes(at: ensuredRoot)
        let initialSources = Self.discoverSources()

        let recorder = RecorderModel(
            sources: initialSources,
            permissions: permStore,
            availableDiskBytes: freeBytes
        )
        self.recorderModel = recorder
        self.projectListModel = ProjectListModel(projects: [])
        self.llmSettingsModel = Self.makeLLMSettingsModel(workspacePath: ensuredRoot.path)
        self.editorModel = Fixtures.editor()
        self.exportModel = ExportModel(timelineDurationUs: Fixtures.editor().timelineDurationUs)

        bindWorkspaceSettingsCallbacks()
        bindProposalReviewCallbacks()
        bindRecorderCallbacks()
        bindTeleprompterCallbacks()
        bindProjectListCallbacks()
        bindEditorAndExportCallbacks()
        startPermissionNotificationObserver()
        refreshHardwareAndPermissions()
        refreshProjectList()
    }

    @discardableResult
    func setWorkspaceDirectory(_ url: URL) -> Result<String, Error> {
        let candidate = url.standardizedFileURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: candidate.path, isDirectory: &isDir) {
            guard isDir.boolValue else {
                return .failure(NSError(
                    domain: "FocusCut.Workspace",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "所选路径不是文件夹：\(candidate.path)"]
                ))
            }
        } else {
            do {
                try fm.createDirectory(at: candidate, withIntermediateDirectories: true)
            } catch {
                return .failure(NSError(
                    domain: "FocusCut.Workspace",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "无法创建目录：\(error.localizedDescription)"]
                ))
            }
        }

        guard fm.isWritableFile(atPath: candidate.path) else {
            return .failure(NSError(
                domain: "FocusCut.Workspace",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "所选目录没有写入权限：\(candidate.path)"]
            ))
        }

        workspaceDirectory = candidate
        llmSettingsModel.workspacePath = candidate.path
        if persistsWorkspacePreference {
            if candidate == Self.defaultWorkspaceDirectory() {
                UserDefaults.standard.removeObject(forKey: AppConstants.workspaceDirectoryDefaultsKey)
            } else {
                UserDefaults.standard.set(candidate.path, forKey: AppConstants.workspaceDirectoryDefaultsKey)
            }
        }
        recorderModel.updateAvailableDiskBytes(DiskPreflight.availableBytes(at: candidate))
        syncWorkspaceQuickTargets()
        refreshProjectList()
        return .success("工程存储位置已切换至 \(WorkspaceRouting.displayLabel(for: candidate))")
    }

    @discardableResult
    func resetWorkspaceDirectory() -> Result<String, Error> {
        let defaultDir = Self.defaultWorkspaceDirectory()
        return setWorkspaceDirectory(defaultDir)
    }

    func requestOpenEditorWindow() {
        editorOpenRequestCount &+= 1
        onRequestOpenEditorWindow?()
    }

    func requestExportSheet() {
        guard editingPackage != nil else { return }
        exportSheetRequestCount &+= 1
    }

    func closeCurrentProject() {
        openProjectTask?.cancel()
        cancelActiveEditorTasks()
        previewAudioPlayer.unload()
        editingPackage = nil
        let fallback = Fixtures.editor()
        editorModel = fallback
        exportModel = ExportModel(timelineDurationUs: fallback.timelineDurationUs)
        bindEditorAndExportCallbacks()
    }

    func applyCatalog(displays: [DisplayDescriptor], windows: [WindowDescriptor]) {
        availableDisplays = displays
        availableWindows = windows
        syncRecorderDeviceCatalog()
    }

    func applyAVDevices(
        ios: [IOSDeviceDescriptor],
        cameras: [AVDeviceDescriptor],
        microphones: [AVDeviceDescriptor]
    ) {
        availableIOSDevices = ios
        availableCameras = cameras
        availableMicrophones = microphones
        syncRecorderDeviceCatalog()
    }

    func cancelActiveEditorTasks() {
        transcriptionGeneration &+= 1
        transcriptionTask?.cancel()
        transcriptionTask = nil

        exportGeneration &+= 1
        exportTask?.cancel()
        exportTask = nil

        llmRoughCutGeneration &+= 1
        llmRoughCutTask?.cancel()
        llmRoughCutTask = nil

        previewGeneration &+= 1
        pendingPreviewRequest = nil
        previewRenderTask?.cancel()
        previewRenderTask = nil
        previewAudioPlayer.pause()
    }

    func openProject(at url: URL, initialPlayheadUs: Int64 = 0, autoTranscribe: Bool = false) {
        openProjectTask?.cancel()
        cancelActiveEditorTasks()
        let pkg = ProjectPackage(root: url)

        openProjectTask = Task { [weak self] in
            guard let self else { return }
            do {
                var project = try pkg.loadProject()
                if project.state != .ready {
                    _ = try await CrashRecovery.recoverIfNeeded(package: pkg)
                    self.refreshProjectList()
                    project = try pkg.loadProject()
                }
                guard !Task.isCancelled else { return }

                guard project.sourceDurationUs > 0 else {
                    self.projectListModel.reportError("工程媒体时长为 0，无法打开")
                    return
                }

                var integrityWarning: String?
                if FileManager.default.fileExists(atPath: MediaIntegrity.manifestURL(in: pkg).path) {
                    do {
                        try MediaIntegrity.verify(in: pkg)
                    } catch {
                        integrityWarning = "原始素材完整性校验异常（D4）：\(error.localizedDescription)"
                    }
                }

                let timeline: Timeline
                if FileManager.default.fileExists(atPath: pkg.timelineJSON.path) {
                    let data = try pkg.loadTimelineData()
                    let decoded = try JSONDecoder().decode(Timeline.self, from: data)
                    if EDLValidator.validate(timeline: decoded, sourceDurationUs: project.sourceDurationUs).isValid {
                        timeline = decoded
                    } else {
                        timeline = Self.fallbackTimeline(for: project)
                    }
                } else {
                    timeline = Self.fallbackTimeline(for: project)
                }

                let transcript: Transcript
                if FileManager.default.fileExists(atPath: pkg.transcriptJSON.path) {
                    transcript = try pkg.loadTranscript()
                } else {
                    transcript = Transcript(language: "zh", model: "none", words: [])
                }

                let events: [MouseEvent] = FileManager.default.fileExists(atPath: pkg.mouseEventsJSONL.path)
                    ? (try pkg.loadMouseEvents()) : []

                let loadState: EditorModel.LoadState = transcript.words.isEmpty && transcript.silences.isEmpty
                    ? .empty : .ready

                let model = EditorModel(
                    project: project,
                    timeline: timeline,
                    transcript: transcript,
                    loadState: loadState,
                    package: pkg,
                    mouseEvents: events
                )
                if let integrityWarning {
                    model.reportPipelineError(integrityWarning)
                }

                await self.previewWorker.resetCache()
                guard !Task.isCancelled else { return }

                model.isAudioMuted = self.isPreviewMuted
                if initialPlayheadUs > 0 {
                    model.playheadUs = min(initialPlayheadUs, project.sourceDurationUs)
                } else if let camTrack = project.tracks.first(where: {
                    $0.type == .camera && MediaTrackImageLoader.isVideoTrack($0) && $0.startOffsetUs > 0
                }) {
                    // 默认跳过摄像头启动偏移与短暂曝光预热，首帧预览直接显示清晰人像。
                    let warmStartUs = camTrack.startOffsetUs + 250_000
                    if warmStartUs < project.sourceDurationUs {
                        model.playheadUs = warmStartUs
                    }
                }
                self.previewAudioPlayer.load(
                    package: pkg,
                    project: project,
                    style: model.style,
                    globalMuted: self.isPreviewMuted
                )

                self.editingPackage = pkg
                self.editorModel = model
                let defaultDest = self.defaultExportURL(for: pkg, spec: .hd1080)
                self.exportModel = ExportModel(
                    timelineDurationUs: model.timelineDurationUs,
                    destinationURL: defaultDest
                )
                self.bindEditorAndExportCallbacks()
                self.refreshPendingProposals()
                self.loadWaveformAsync(for: pkg, project: project, into: model)
                self.schedulePreviewRender()
                self.requestOpenEditorWindow()

                if autoTranscribe && transcript.words.isEmpty {
                    self.runTranscription()
                }
            } catch is CancellationError {
                return
            } catch {
                self.projectListModel.reportError("打开工程失败：\(error.localizedDescription)")
            }
        }
    }

    private static func fallbackTimeline(for project: Project) -> Timeline {
        let hasIOSOnly = project.tracks.contains { $0.type == .iosScreen }
            && !project.tracks.contains { $0.type == .macScreen }
        let seg = Segment(
            id: "seg_0001",
            sourceStartUs: 0,
            sourceEndUs: project.sourceDurationUs,
            status: .keep,
            layout: hasIOSOnly ? .iosShowcase : .macWithPip,
            audioFadeUs: AppConstants.audioCrossfadeUs
        )
        return Timeline(segments: [seg], zooms: [])
    }
}
