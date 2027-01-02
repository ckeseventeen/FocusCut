import Foundation
import AppKit

/// 工程库管理：刷新列表、工程包重命名、移入废纸篓与波形异步计算。
@MainActor
extension AppRuntimeBridge {

    func refreshProjectList() {
        syncWorkspaceQuickTargets()
        let manager = FileManager.default
        guard let urls = try? manager.contentsOfDirectory(
            at: workspaceDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            projectListModel.replaceAll([])
            return
        }

        let decoder = JSONDecoder()
        var summaries: [ProjectSummary] = []
        for url in urls where url.pathExtension == "focuscut" {
            let pkg = ProjectPackage(root: url)
            guard let data = try? Data(contentsOf: pkg.projectJSON),
                  let project = try? decoder.decode(Project.self, from: data) else { continue }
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

    nonisolated static func loadProjectPayload(package pkg: ProjectPackage) throws -> ProjectOpenResult {
        let decoder = JSONDecoder()
        let project = try decoder.decode(Project.self, from: Data(contentsOf: pkg.projectJSON))
        if project.state != .ready {
            return .needsRecovery
        }
        guard project.sourceDurationUs > 0 else {
            return .zeroDuration
        }

        let timeline: Timeline
        if FileManager.default.fileExists(atPath: pkg.timelineJSON.path) {
            let data = try pkg.loadTimelineData()
            let decoded = try decoder.decode(Timeline.self, from: data)
            if EDLValidator.validate(timeline: decoded, sourceDurationUs: project.sourceDurationUs).isValid {
                timeline = decoded
            } else {
                timeline = fallbackTimeline(for: project)
            }
        } else {
            timeline = fallbackTimeline(for: project)
        }

        let transcript: Transcript
        if FileManager.default.fileExists(atPath: pkg.transcriptJSON.path) {
            transcript = try decoder.decode(Transcript.self, from: Data(contentsOf: pkg.transcriptJSON))
        } else {
            transcript = Transcript(language: "zh", model: "none", words: [])
        }

        let events: [MouseEvent] = FileManager.default.fileExists(atPath: pkg.mouseEventsJSONL.path)
            ? (try pkg.loadMouseEvents()) : []
        let cursorIndex = CursorSmoother.buildIndex(from: events)
        let hasChecksums = FileManager.default.fileExists(atPath: MediaIntegrity.manifestURL(in: pkg).path)

        return .loaded(LoadedProjectPayload(
            project: project,
            timeline: timeline,
            transcript: transcript,
            mouseEvents: events,
            cursorIndex: cursorIndex,
            hasChecksumsManifest: hasChecksums
        ))
    }

    nonisolated static func fallbackTimeline(for project: Project) -> Timeline {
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

    struct LoadedProjectPayload: Sendable {
        let project: Project
        let timeline: Timeline
        let transcript: Transcript
        let mouseEvents: [MouseEvent]
        let cursorIndex: CursorSmoother.CursorEventIndex
        let hasChecksumsManifest: Bool
    }

    enum ProjectOpenResult: Sendable {
        case needsRecovery
        case zeroDuration
        case loaded(LoadedProjectPayload)
    }

    func loadWaveformAsync(for package: ProjectPackage, project: Project, into model: EditorModel) {
        guard let audioTrack = project.tracks.first(where: { $0.type == .microphone })
            ?? project.tracks.first(where: { $0.type == .systemAudio }),
              audioTrack.file.lowercased().hasSuffix(".wav") else {
            return
        }
        Task.detached(priority: .utility) {
            guard let wave = try? package.loadWave(for: audioTrack) else { return }
            let bins = RMSEnvelope.waveformBins(wave: wave, binCount: 220)
            await MainActor.run {
                model.updateWaveformBins(bins)
            }
        }
    }

    func renameProject(at url: URL, to rawName: String) -> Bool {
        if recordingPackage?.root.standardizedFileURL == url.standardizedFileURL {
            projectListModel.reportError("正在录制该工程，请停止后再重命名")
            return false
        }
        let cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>"))
            .joined(separator: "_")
        guard !cleaned.isEmpty else {
            projectListModel.reportError("工程名称不能为空")
            return false
        }
        let targetURL = url.deletingLastPathComponent()
            .appendingPathComponent("\(cleaned).focuscut", isDirectory: true)
        guard targetURL.standardizedFileURL != url.standardizedFileURL else { return true }
        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            projectListModel.reportError("已存在同名工程“\(cleaned)”")
            return false
        }

        let wasEditing = editingPackage?.root.standardizedFileURL == url.standardizedFileURL
        let savedPlayheadUs = wasEditing ? editorModel.playheadUs : 0
        if wasEditing {
            cancelActiveEditorTasks()
            previewAudioPlayer.unload()
        }

        do {
            try FileManager.default.moveItem(at: url, to: targetURL)
            refreshProjectList()
            if wasEditing {
                openProject(at: targetURL, initialPlayheadUs: savedPlayheadUs)
            }
            return true
        } catch {
            projectListModel.reportError("重命名失败：\(error.localizedDescription)")
            return false
        }
    }

    func moveProjectToTrash(_ url: URL) -> Bool {
        if recordingPackage?.root.standardizedFileURL == url.standardizedFileURL {
            projectListModel.reportError("正在录制该工程，请先停止录制后再删除")
            return false
        }
        if editingPackage?.root.standardizedFileURL == url.standardizedFileURL {
            closeCurrentProject()
        }
        do {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                // 部分临时测试目录不支持废纸篓，显式回退直接删除。
                try FileManager.default.removeItem(at: url)
            }
            refreshProjectList()
            return true
        } catch {
            projectListModel.reportError("删除工程失败：\(error.localizedDescription)")
            return false
        }
    }

    func bindProjectListCallbacks() {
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
        projectListModel.onRenameProject = { [weak self] summary, newName in
            guard let self, let url = summary.packageURL else { return false }
            return self.renameProject(at: url, to: newName)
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
            return self.moveProjectToTrash(url)
        }
    }
}
