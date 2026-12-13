import Foundation
import AppKit
import CoreGraphics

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
        editorModel.onRequestLLMRoughCut = { [weak self] in
            self?.runLLMRoughCut()
        }
        editorModel.onPlayheadOrStyleChanged = { [weak self] in
            self?.schedulePreviewRender()
            if let self {
                self.exportModel.updateTimelineDuration(self.editorModel.timelineDurationUs)
            }
        }
        editorModel.onPlaybackChanged = { [weak self] isPlaying, sourceUs in
            guard let self else { return }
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
    }

    /// 合并调度离屏预览渲染：运行在后台 `PreviewRenderWorker` 上，播放时不粗暴取消在途帧导致预览饿死。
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
            outputSize: CGSize(width: 960, height: 540)
        )
        pendingPreviewRequest = request

        guard previewRenderTask == nil else { return }
        let generation = previewGeneration
        previewRenderTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.previewGeneration == generation {
                    self.previewRenderTask = nil
                }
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

    private func runTranscription() {
        guard let pkg = editingPackage else {
            editorModel.finishTranscribing()
            return
        }
        transcriptionGeneration &+= 1
        let generation = transcriptionGeneration
        transcriptionTask?.cancel()
        editorModel.startTranscribing()

        transcriptionTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.transcriptionGeneration == generation {
                    self.transcriptionTask = nil
                }
            }
            do {
                _ = try await TranscriptionService.transcribe(
                    package: pkg,
                    engine: .auto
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
                _ = try RoughCutService.runOfflineSilenceCut(package: pkg)
                let decoded = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
                editorModel.replaceTimelineFromDisk(decoded)
                schedulePreviewRender()
            } catch {
                editorModel.reportPipelineError(error.localizedDescription)
            }
        } else {
            editorModel.applyOfflineSilenceCutInMemory()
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
                if self.llmRoughCutGeneration == generation {
                    self.llmRoughCutTask = nil
                }
            }
            do {
                _ = try await RoughCutService.runLLMRoughCut(package: pkg, provider: client)
                guard !Task.isCancelled, self.llmRoughCutGeneration == generation else { return }
                let decoded = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
                let transcript = try pkg.loadTranscript()
                self.editorModel.replaceTranscript(transcript)
                self.editorModel.replaceTimelineFromDisk(decoded)
                self.schedulePreviewRender()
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
        case .gif: .gif
        case .fcpxml: .fcpxml
        }

        exportTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.exportGeneration == generation {
                    self.exportTask = nil
                }
            }
            do {
                let report = try await ExportService.export(
                    package: pkg,
                    preset: preset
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
