import Foundation
import AppKit
import CoreGraphics
import UniformTypeIdentifiers

extension AppRuntimeBridge {

    func bindEditorAndExportCallbacks() {
        editorModel.onRequestTranscribe = { [weak self] in
            self?.runTranscription()
        }
        editorModel.onCancelTranscribe = { [weak self] in
            guard let self else { return }
            self.transcriptionGeneration &+= 1
            self.transcriptionTask?.cancel()
            self.transcriptionTask = nil
        }
        editorModel.onRequestOfflineSilenceCut = { [weak self] in
            self?.runOfflineSilenceCut()
        }
        editorModel.onRequestScriptRoughCut = { [weak self] in
            self?.runScriptAlignedRoughCut()
        }
        editorModel.onRequestFillerCut = { [weak self] in
            self?.runOfflineFillerCut()
        }
        editorModel.onRequestLLMRoughCut = { [weak self] in
            self?.runLLMRoughCut()
        }
        editorModel.onPlayheadOrStyleChanged = { [weak self] in
            guard let self else { return }
            self.schedulePreviewRender()
            self.previewAudioPlayer.updateMix(style: self.editorModel.style, globalMuted: self.isPreviewMuted)
            self.exportModel.updateTimelineDuration(self.editorModel.timelineDurationUs)
        }
        editorModel.onMixChanged = { [weak self] style, globalMuted in
            guard let self else { return }
            self.isPreviewMuted = globalMuted
            self.previewAudioPlayer.updateMix(style: style, globalMuted: globalMuted)
        }
        editorModel.onPlaybackChanged = { [weak self] isPlaying, sourceUs in
            guard let self else { return }
            self.previewAudioPlayer.updateMix(style: self.editorModel.style, globalMuted: self.isPreviewMuted)
            if isPlaying && !self.isPreviewMuted {
                self.previewAudioPlayer.play(fromSourceUs: sourceUs)
            } else {
                self.previewAudioPlayer.pause()
            }
        }
        editorModel.onAudioSync = { [weak self] sourceUs in
            guard let self, !self.isPreviewMuted else { return }
            self.previewAudioPlayer.sync(toSourceUs: sourceUs)
        }
        editorModel.onToggleMute = { [weak self] muted in
            guard let self else { return }
            self.isPreviewMuted = muted
            self.previewAudioPlayer.updateMix(style: self.editorModel.style, globalMuted: muted)
            if muted {
                self.previewAudioPlayer.pause()
            }
        }

        exportModel.onStartExport = { [weak self] spec in
            self?.startRealExport(spec: spec)
        }
        exportModel.onCancelExport = { [weak self] in
            guard let self else { return }
            self.exportGeneration &+= 1
            self.exportTask?.cancel()
            self.exportTask = nil
        }
        exportModel.onRevealOutput = { url in
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        exportModel.onChooseDestination = { [weak self] spec in
            self?.chooseExportDestination(for: spec)
        }
    }

    func defaultExportURL(for package: ProjectPackage, spec: ExportModel.Spec) -> URL {
        let baseName = package.root.deletingPathExtension().lastPathComponent
        let suffix: String = switch spec {
        case .uhd4k60: "_4k"
        case .hd1080: "_1080p"
        case .vertical3x4: "_3x4"
        default: ""
        }
        let filename = "\(baseName)\(suffix).\(spec.fileExtension)"
        let storedLastDir: URL? = persistsWorkspacePreference
            ? UserDefaults.standard.string(forKey: AppConstants.lastExportDirectoryDefaultsKey)
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
            : nil
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        let targetDir = WorkspaceRouting.resolveDefaultExportDirectory(
            for: package.root,
            lastExportDirectory: storedLastDir,
            desktopDirectory: desktop
        )
        return targetDir.appendingPathComponent(filename)
    }

    func chooseExportDestination(for spec: ExportModel.Spec) {
        let panel = NSSavePanel()
        panel.title = "选择成片保存位置"
        panel.prompt = "保存"
        if let current = exportModel.destinationURL {
            panel.directoryURL = current.deletingLastPathComponent()
            panel.nameFieldStringValue = current.lastPathComponent
        } else if let pkg = editingPackage {
            let suggestion = defaultExportURL(for: pkg, spec: spec)
            panel.directoryURL = suggestion.deletingLastPathComponent()
            panel.nameFieldStringValue = suggestion.lastPathComponent
        }
        if let type = UTType(filenameExtension: spec.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let pkg = editingPackage,
           (try? ExportService.validateOutputURL(url, package: pkg)) == nil {
            exportModel.markFailed(reason: "禁止保存到工程包只读 media/ 目录，请选择其他位置")
            return
        }
        if persistsWorkspacePreference {
            let parentDir = url.deletingLastPathComponent().standardizedFileURL
            UserDefaults.standard.set(parentDir.path, forKey: AppConstants.lastExportDirectoryDefaultsKey)
        }
        exportModel.updateDestinationURL(url)
    }

    func schedulePreviewRender() {
        guard let pkg = editingPackage else {
            pendingPreviewRequest = nil
            editorModel.updatePreviewFrameImage(nil)
            return
        }
        let request = PreviewRenderRequest(
            package: pkg,
            project: editorModel.projectWithCurrentStyle,
            timeline: editorModel.timeline,
            sourceUs: editorModel.playheadUs,
            events: editorModel.mouseEvents,
            smoothedCursorSamples: editorModel.smoothedCursorSamples,
            cursorIndex: editorModel.cursorIndex,
            outputSize: CGSize(width: 960, height: 540),
            transcript: editorModel.transcript
        )
        pendingPreviewRequest = request

        guard previewRenderTask == nil else { return }
        let generation = previewGeneration
        previewRenderTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.previewGeneration == generation { self.previewRenderTask = nil }
            }
            while !Task.isCancelled && self.previewGeneration == generation {
                guard let next = self.pendingPreviewRequest else { break }
                self.pendingPreviewRequest = nil
                let rendered = await self.previewWorker.render(next)
                guard !Task.isCancelled && self.previewGeneration == generation else { break }
                self.editorModel.updatePreviewFrameImage(rendered)
            }
        }
    }

    func latestSnapshotName(in package: ProjectPackage) -> String? {
        try? TimelineSnapshotStore(package: package).listSnapshots().last?.lastPathComponent
    }

    func runTranscription() {
        guard let pkg = editingPackage else {
            editorModel.finishTranscribing()
            return
        }
        transcriptionGeneration &+= 1
        let generation = transcriptionGeneration
        let language = llmSettingsModel.transcriptionLanguage
        transcriptionTask?.cancel()
        editorModel.startTranscribing()

        transcriptionTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.transcriptionGeneration == generation { self.transcriptionTask = nil }
            }
            do {
                let summary = try await TranscriptionService.transcribe(
                    package: pkg,
                    engine: .auto,
                    language: language
                ) { [weak self] doneUs, _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.transcriptionGeneration == generation else { return }
                        self.editorModel.updateTranscribing(doneUs: doneUs)
                    }
                }
                guard !Task.isCancelled, self.transcriptionGeneration == generation else { return }
                let loaded = try pkg.loadTranscript()
                self.editorModel.replaceTranscript(loaded)
                self.editorModel.finishTranscribing()
                if loaded.words.isEmpty && summary.engine == TranscriptionEngine.silenceFallback.rawValue {
                    self.editorModel.reportPipelineError(
                        "仅提取了静音停顿（0 词）：未检测到 Whisper CLI 或离线语音识别授权，请在「设置 → 语音转写」配置。"
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.transcriptionGeneration == generation else { return }
                self.editorModel.failTranscribing(reason: error.localizedDescription)
            }
        }
    }

    private func runOfflineSilenceCut() {
        if let pkg = editingPackage {
            do {
                let beforeSnap = latestSnapshotName(in: pkg)
                let report = try RoughCutService.runOfflineSilenceCut(package: pkg)
                let decoded = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
                let snapshotCreated = latestSnapshotName(in: pkg) != beforeSnap
                if decoded != editorModel.timeline {
                    editorModel.replaceTimelineFromDisk(decoded, snapshotCreated: snapshotCreated)
                    editorModel.clearPipelineMessage()
                } else {
                    editorModel.reportPipelineError(report.summary)
                }
            } catch {
                editorModel.reportPipelineError(error.localizedDescription)
            }
        } else {
            editorModel.applyOfflineSilenceCutInMemory()
        }
    }

    private func runScriptAlignedRoughCut() {
        guard let pkg = editingPackage else {
            editorModel.reportPipelineError("当前为演示夹具，请先打开或录制带脚本的真实工程")
            return
        }
        do {
            let fm = FileManager.default
            let beforeSnap = latestSnapshotName(in: pkg)
            let previousTimelineData = fm.fileExists(atPath: pkg.timelineJSON.path) ? (try? pkg.loadTimelineData()) : nil
            let report = try RoughCutService.runScriptAlignedRoughCut(package: pkg)
            let snapshotCreated = latestSnapshotName(in: pkg) != beforeSnap
            var transcriptChanged = false
            if fm.fileExists(atPath: pkg.transcriptJSON.path) {
                let transcript = try pkg.loadTranscript()
                if transcript != editorModel.transcript {
                    editorModel.replaceTranscript(transcript)
                    transcriptChanged = true
                }
            }
            if fm.fileExists(atPath: pkg.timelineJSON.path) {
                let newTimelineData = try pkg.loadTimelineData()
                let timelineChanged = newTimelineData != previousTimelineData
                if timelineChanged || transcriptChanged {
                    let decoded = try JSONDecoder().decode(Timeline.self, from: newTimelineData)
                    editorModel.replaceTimelineFromDisk(decoded, snapshotCreated: snapshotCreated)
                }
            }
            editorModel.reportPipelineError(report.summary)
        } catch {
            editorModel.reportPipelineError(error.localizedDescription)
        }
    }

    private func runLLMRoughCut() {
        guard let pkg = editingPackage else {
            editorModel.reportPipelineError("当前为演示夹具，请先打开或录制真实工程")
            return
        }
        guard llmRoughCutTask == nil else {
            editorModel.reportPipelineError("AI 粗剪正在执行中，请稍候")
            return
        }
        llmRoughCutGeneration &+= 1
        let generation = llmRoughCutGeneration
        let client = currentLLMClient()

        llmRoughCutTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.llmRoughCutGeneration == generation { self.llmRoughCutTask = nil }
            }
            do {
                let fm = FileManager.default
                let beforeSnap = self.latestSnapshotName(in: pkg)
                _ = try await RoughCutService.runLLMRoughCut(package: pkg, provider: client)
                guard !Task.isCancelled, self.llmRoughCutGeneration == generation else { return }
                let snapshotCreated = self.latestSnapshotName(in: pkg) != beforeSnap
                let transcript = try pkg.loadTranscript()
                let transcriptChanged = transcript != self.editorModel.transcript
                if transcriptChanged {
                    self.editorModel.replaceTranscript(transcript)
                }
                if fm.fileExists(atPath: pkg.timelineJSON.path) {
                    let decoded = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
                    if decoded != self.editorModel.timeline || snapshotCreated {
                        self.editorModel.replaceTimelineFromDisk(decoded, snapshotCreated: snapshotCreated)
                    } else if transcriptChanged {
                        self.schedulePreviewRender()
                    }
                } else if transcriptChanged {
                    self.schedulePreviewRender()
                }
            } catch is CancellationError {
                return
            } catch LLMError.missingAPIKey {
                guard !Task.isCancelled, self.llmRoughCutGeneration == generation else { return }
                self.editorModel.reportPipelineError("尚未配置大模型 API Key，请按 ⌘, 打开设置保存到系统钥匙串。")
            } catch {
                guard !Task.isCancelled, self.llmRoughCutGeneration == generation else { return }
                self.editorModel.reportPipelineError(error.localizedDescription)
            }
        }
    }

    private func startRealExport(spec: ExportModel.Spec) {
        exportGeneration &+= 1
        let generation = exportGeneration
        exportTask?.cancel()

        guard let pkg = editingPackage else {
            exportModel.markFailed(reason: "当前为骨架预览夹具，请先录制或打开真实 .focuscut 工程后导出")
            return
        }

        let preset: ExportFormatPreset = switch spec {
        case .hd1080: .mp4_1080p60
        case .uhd4k60: .mp4_4k60
        case .vertical3x4: .mp4_3x4
        case .wav: .wav
        case .gif: .gif
        case .fcpxml: .fcpxml
        case .srt: .srt
        }
        let targetURL = exportModel.destinationURL ?? defaultExportURL(for: pkg, spec: spec)
        let normalizeLoudness = exportModel.normalizeLoudness

        exportTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.exportGeneration == generation { self.exportTask = nil }
            }
            do {
                let report = try await ExportService.export(
                    package: pkg,
                    preset: preset,
                    outputURL: targetURL,
                    normalizeLoudness: normalizeLoudness
                ) { [weak self] doneUs, _, remainingUs in
                    Task { @MainActor [weak self] in
                        guard let self, self.exportGeneration == generation else { return }
                        self.exportModel.updateProgress(doneUs: doneUs, remainingUs: remainingUs)
                    }
                }
                guard !Task.isCancelled, self.exportGeneration == generation else { return }
                self.exportModel.markFinished(outputURL: URL(fileURLWithPath: report.outputPath))
            } catch is CancellationError {
                return
            } catch VideoExportError.cancelled {
                return
            } catch {
                guard !Task.isCancelled, self.exportGeneration == generation else { return }
                self.exportModel.markFailed(reason: error.localizedDescription)
            }
        }
    }
}
