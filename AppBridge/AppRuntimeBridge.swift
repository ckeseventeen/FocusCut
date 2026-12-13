import Foundation
import AppKit
import CoreGraphics

/// App 运行时桥接层（把 Capture / Render / AI 与 UI 解耦，确保 UI/ 零底层音视频 framework import）。
@MainActor
@Observable
final class AppRuntimeBridge {

    let workspaceDirectory: URL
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

    init(workspaceDirectory: URL? = nil) {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let defaultRoot = workspaceDirectory ?? movies.appendingPathComponent("FocusCut", isDirectory: true)
        self.workspaceDirectory = defaultRoot
        try? FileManager.default.createDirectory(at: defaultRoot, withIntermediateDirectories: true)

        let permStore = PermissionStore(statuses: Self.mappedPermissions())
        let freeBytes = DiskPreflight.availableBytes(at: defaultRoot)
        let initialSources = Self.discoverSources()

        let recorder = RecorderModel(
            sources: initialSources,
            permissions: permStore,
            availableDiskBytes: freeBytes
        )
        self.recorderModel = recorder
        self.projectListModel = ProjectListModel(projects: [])
        self.llmSettingsModel = Self.makeLLMSettingsModel()
        self.editorModel = Fixtures.editor()
        self.exportModel = ExportModel(timelineDurationUs: Fixtures.editor().timelineDurationUs)

        bindRecorderCallbacks()
        bindProjectListCallbacks()
        bindEditorAndExportCallbacks()
        startPermissionNotificationObserver()
        refreshHardwareAndPermissions()
        refreshProjectList()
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
    }

    func applyAVDevices(
        ios: [IOSDeviceDescriptor],
        cameras: [AVDeviceDescriptor],
        microphones: [AVDeviceDescriptor]
    ) {
        availableIOSDevices = ios
        availableCameras = cameras
        availableMicrophones = microphones
        recorderModel.syncDevices(
            ios: ios.first?.name,
            camera: cameras.first?.name,
            microphone: microphones.first?.name
        )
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

    // MARK: - 工程包管理

    func refreshProjectList() {
        let manager = FileManager.default
        guard let urls = try? manager.contentsOfDirectory(
            at: workspaceDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            projectListModel.replaceAll([])
            return
        }

        var summaries: [ProjectSummary] = []
        for url in urls where url.pathExtension == "focuscut" {
            let pkg = ProjectPackage(root: url)
            guard let project = try? pkg.loadProject() else { continue }
            summaries.append(ProjectSummary(
                id: url.path,
                name: url.deletingPathExtension().lastPathComponent,
                createdAt: project.createdAt,
                durationUs: project.sourceDurationUs,
                trackCount: project.tracks.count,
                state: project.state,
                packageURL: url
            ))
        }
        summaries.sort { $0.createdAt > $1.createdAt }
        projectListModel.replaceAll(summaries)
    }

    func openProject(at url: URL, initialPlayheadUs: Int64 = 0) {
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

                // D4：打开工程时核验原始素材 SHA-256 只读清单（存在时强校验）。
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

                let events: [MouseEvent]
                if FileManager.default.fileExists(atPath: pkg.mouseEventsJSONL.path) {
                    events = try pkg.loadMouseEvents()
                } else {
                    events = []
                }

                let loadState: EditorModel.LoadState = transcript.words.isEmpty && transcript.silences.isEmpty
                    ? .empty
                    : .ready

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
                }
                self.previewAudioPlayer.load(package: pkg, project: project)

                self.editingPackage = pkg
                self.editorModel = model
                self.exportModel = ExportModel(timelineDurationUs: model.timelineDurationUs)
                self.bindEditorAndExportCallbacks()
                self.schedulePreviewRender()
                self.requestOpenEditorWindow()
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

    private func bindProjectListCallbacks() {
        projectListModel.onOpenProject = { [weak self] summary in
            guard let self, let url = summary.packageURL else { return }
            self.openProject(at: url)
        }
        projectListModel.onOpenProjectFromDisk = { [weak self] in
            self?.presentOpenProjectPanel()
        }
        projectListModel.onDropURLs = { [weak self] urls in
            self?.handleDroppedURLs(urls)
        }
        projectListModel.onRevealProject = { summary in
            guard let url = summary.packageURL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        projectListModel.onRecoverProject = { [weak self] summary in
            guard let self, let url = summary.packageURL else { return }
            Task {
                do {
                    _ = try await CrashRecovery.recoverIfNeeded(package: ProjectPackage(root: url))
                    self.refreshProjectList()
                } catch {
                    self.projectListModel.reportError("恢复工程失败：\(error.localizedDescription)")
                }
            }
        }
        projectListModel.onDeleteProject = { [weak self] summary in
            guard let self, let url = summary.packageURL else { return true }
            if self.recordingPackage?.root.standardizedFileURL == url.standardizedFileURL {
                self.projectListModel.reportError("正在录制该工程，请先停止录制后再删除")
                return false
            }
            if self.editingPackage?.root.standardizedFileURL == url.standardizedFileURL {
                self.closeCurrentProject()
            }
            do {
                try FileManager.default.removeItem(at: url)
                self.refreshProjectList()
                return true
            } catch {
                self.projectListModel.reportError("删除工程失败：\(error.localizedDescription)")
                return false
            }
        }
    }
}
